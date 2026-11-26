"""Extract hand coordinates from a webcam or image using MediaPipe Tasks."""

from __future__ import annotations

import argparse
from collections import deque
from contextlib import ExitStack
import json
from pathlib import Path
import sys
import time
import socket

import cv2
import mediapipe as mp
import numpy as np
from mediapipe.tasks import python
from mediapipe.tasks.python import vision

if __package__:
    from .camera_selection import list_cameras, resolve_camera
    from .depth_calibration import RelativeDepthCalibration
else:
    from camera_selection import list_cameras, resolve_camera
    from depth_calibration import RelativeDepthCalibration

DEFAULT_MODEL = Path(__file__).resolve().parent / "models" / "hand_landmarker.task"
LANDMARK_NAMES = (
    "wrist", "thumb_cmc", "thumb_mcp", "thumb_ip", "thumb_tip",
    "index_finger_mcp", "index_finger_pip", "index_finger_dip", "index_finger_tip",
    "middle_finger_mcp", "middle_finger_pip", "middle_finger_dip", "middle_finger_tip",
    "ring_finger_mcp", "ring_finger_pip", "ring_finger_dip", "ring_finger_tip",
    "pinky_mcp", "pinky_pip", "pinky_dip", "pinky_tip",
)
CONNECTIONS = (
    (0, 1), (1, 2), (2, 3), (3, 4), (0, 5), (5, 6), (6, 7), (7, 8),
    (5, 9), (9, 10), (10, 11), (11, 12), (9, 13), (13, 14), (14, 15),
    (15, 16), (13, 17), (0, 17), (17, 18), (18, 19), (19, 20),
)
WINDOW_TITLE = "Hand tracking - K: calibrate | R: reset | Q: quit"
COORDINATE_SPACES = ("normalized", "pixel", "world_meters")
PREVIEW_WIDTH, PREVIEW_HEIGHT = 1280, 800
CAMERA_VIEW_WIDTH, CAMERA_VIEW_HEIGHT = 860, 590
HEADER_HEIGHT = 190
CALIBRATE_BUTTON = (15, 87, 205, 122)
RESET_BUTTON = (215, 87, 335, 122)
NEXT_HAND_BUTTON = (875, 198, 1265, 230)


def preview_action_at(x: int, y: int) -> str | None:
    for action, (left, top, right, bottom) in (
        ("calibrate", CALIBRATE_BUTTON), ("reset", RESET_BUTTON),
        ("next_hand", NEXT_HAND_BUTTON),
    ):
        if left <= x <= right and top <= y <= bottom:
            return action
    return None


def extract_coordinates(result, width: int, height: int, timestamp_ms: int,
                        mirrored: bool = False) -> dict:
    """Convert a HandLandmarkerResult into a JSON-compatible frame record.

    Normalized z is wrist-relative depth, not meters. World coordinates are
    meters relative to each hand's center, not its position in the room.
    Hand list order is not a persistent tracking ID.
    """
    hands = []
    for landmarks, world_landmarks, categories in zip(
        result.hand_landmarks, result.hand_world_landmarks, result.handedness
    ):
        category = max(categories, key=lambda item: item.score)
        points = []
        for index, (point, world) in enumerate(zip(landmarks, world_landmarks)):
            points.append({
                "index": index,
                "name": LANDMARK_NAMES[index],
                "normalized": {"x": point.x, "y": point.y, "z": point.z},
                # Keep floating point, unclamped values for downstream consumers.
                "pixel": {"x": point.x * width, "y": point.y * height},
                "world_meters": {"x": world.x, "y": world.y, "z": world.z},
            })
        hands.append({
            "handedness": category.category_name,
            "handedness_score": category.score,
            "landmarks": points,
        })
    return {
        "timestamp_ms": timestamp_ms,
        "image_width": width,
        "image_height": height,
        "mirrored": mirrored,
        "hands": hands,
    }


def draw_landmarks(frame, record: dict) -> None:
    """Draw the exported coordinates onto the same frame used for inference."""
    for hand in record["hands"]:
        points = [
            (round(point["pixel"]["x"]), round(point["pixel"]["y"]))
            for point in hand["landmarks"]
        ]
        for start, end in CONNECTIONS:
            cv2.line(frame, points[start], points[end], (80, 220, 80), 2)
        for index, point in enumerate(points):
            cv2.circle(frame, point, 4, (0, 180, 255), -1)
            cv2.putText(frame, str(index), point, cv2.FONT_HERSHEY_SIMPLEX,
                        0.35, (255, 255, 255), 1)
        x, y = points[0]
        delta = hand.get("calibrated_depth", {}).get("depth_change_ratio")
        label = hand["handedness"]
        if delta is not None:
            label += f" | Z {delta:+.1%} (est)"
        cv2.putText(frame, label, (x, max(20, y - 15)),
                    cv2.FONT_HERSHEY_SIMPLEX, 0.7, (255, 255, 255), 2)


def create_preview(frame, record: dict, coordinate_space: str,
                   previous_frame_ms: float | None, frame_times,
                   calibration_enabled: bool = True,
                   selected_hand: int = 0) -> object:
    """Use a fixed canvas and camera area regardless of the number of hands."""
    draw_landmarks(frame, record)
    scale = min(CAMERA_VIEW_WIDTH / frame.shape[1], CAMERA_VIEW_HEIGHT / frame.shape[0])
    image_width = max(1, round(frame.shape[1] * scale))
    image_height = max(1, round(frame.shape[0] * scale))
    frame = cv2.resize(frame, (image_width, image_height),
                       interpolation=cv2.INTER_AREA if scale < 1 else cv2.INTER_LINEAR)
    preview = np.full((PREVIEW_HEIGHT, PREVIEW_WIDTH, 3), 25, dtype=np.uint8)
    image_x = (CAMERA_VIEW_WIDTH - image_width) // 2
    image_y = HEADER_HEIGHT + (CAMERA_VIEW_HEIGHT - image_height) // 2
    preview[image_y:image_y + image_height, image_x:image_x + image_width] = frame
    hand_count = len(record["hands"])

    def text(line, x, y, color=(225, 225, 225), size=0.48):
        # Header/footer messages also fit smaller camera and still-image sizes.
        text_width = cv2.getTextSize(line, cv2.FONT_HERSHEY_SIMPLEX, size, 1)[0][0]
        available_width = preview.shape[1] - x - 12
        if text_width > available_width:
            size *= available_width / text_width
        cv2.putText(preview, line, (x, y), cv2.FONT_HERSHEY_SIMPLEX,
                    size, color, 1, cv2.LINE_AA)

    timing = record["timing"]
    text(f"Model: {timing['inference_ms']:.2f} ms  |  "
         f"Capture + processing: {timing['processing_ms']:.2f} ms", 15, 25, size=0.6)
    loop_label = "warming up" if previous_frame_ms is None else f"{previous_frame_ms:.2f} ms"
    fps_label = f"{1000 * len(frame_times) / sum(frame_times):.1f}" if frame_times else "--"
    text(f"Previous full frame: {loop_label}  |  FPS (last 30): {fps_label}  |  "
         f"Hands: {hand_count}", 15, 53)
    text("Full frame includes capture, model, JSON output, drawing and display wait.", 15, 73)
    for label, (left, top, right, bottom) in (
        ("Calibrate (K)", CALIBRATE_BUTTON), ("Reset (R)", RESET_BUTTON),
    ):
        color = (90, 95, 55) if calibration_enabled else (55, 55, 55)
        cv2.rectangle(preview, (left, top), (right, bottom), color, -1)
        text(label, left + 12, top + 24, size=0.55)
    text("Tab: next hand | C: coordinate units | Q / Escape: quit", 350, 110)
    calibration = record.get("depth_calibration", {})
    message = (calibration.get("message", "Click Calibrate to set a baseline.")
               if calibration_enabled else "Depth calibration requires a live camera.")
    text(message, 15, 148, (80, 220, 255), size=0.55)
    text("Depth is estimated from palm size. Keep the camera, zoom and palm angle steady.",
         15, 172, size=0.48)

    units = {
        "normalized": "Normalized XYZ (wrist Z stays near 0)",
        "pixel": "Image pixels XY (origin: top left)",
        "world_meters": "World XYZ meters (hand-centered)",
    }
    left, top, right, bottom = NEXT_HAND_BUTTON
    cv2.rectangle(preview, (left, top), (right, bottom), (70, 65, 55), -1)
    text("Next hand (Tab)", left + 12, top + 22, size=0.52)
    if not hand_count:
        text("No hands detected", CAMERA_VIEW_WIDTH + 15, HEADER_HEIGHT + 75)
    else:
        # Stable left/right order keeps the panel from swapping when the model
        # changes detection order. All hands remain drawn and exported.
        ordered_hands = sorted(record["hands"], key=lambda hand: hand["handedness"])
        hand_index = selected_hand % hand_count
        hand = ordered_hands[hand_index]
        x, y = CAMERA_VIEW_WIDTH + 15, HEADER_HEIGHT + 66
        text(f"{hand_index + 1}/{hand_count}", right - 55, top + 22)
        text(f"{hand['handedness']} hand  |  label confidence "
             f"{hand['handedness_score']:.1%}", x, y, (80, 220, 80))
        depth = hand.get("calibrated_depth", {})
        delta = depth.get("depth_change_ratio")
        if delta is None:
            text("Wrist Z (estimated): --", x, y + 30, (80, 220, 255), size=0.52)
            text(depth.get("reason") or "Calibrate this hand first", x, y + 53, size=0.4)
        else:
            text(f"Wrist Z (estimated): {delta:+.1%}", x, y + 30, (80, 220, 255), size=0.52)
            direction = ("Toward camera" if delta < -0.005 else
                         "Away from camera" if delta > 0.005 else "At baseline")
            text(f"{direction} | % of baseline camera distance", x, y + 53, size=0.4)
        text(units[coordinate_space], x, y + 80, size=0.43)
        text("ID  Joint", x, y + 109)
        for column, axis in enumerate(("x", "y", "z")):
            if axis == "z" and coordinate_space == "pixel":
                continue
            text(axis.upper(), x + 215 + column * 62, y + 109)
        for point in hand["landmarks"]:
            row_y = y + 135 + point["index"] * 18
            name = point["name"].replace("_finger", "")
            text(f"{point['index']:02d}  {name}", x, row_y, size=0.43)
            for column, (axis, value) in enumerate(point[coordinate_space].items()):
                label = f"{value:.1f}" if coordinate_space == "pixel" else f"{value:.3f}"
                text(label, x + 200 + column * 62, row_y, size=0.4)
    text("All hands are tracked and exported. Tab switches the coordinate table. Drag the window edge to resize.",
         15, preview.shape[0] - 6, size=0.43)
    return preview


def positive_int(value: str) -> int:
    number = int(value)
    if number < 1:
        raise argparse.ArgumentTypeError("must be at least 1")
    return number


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)

    parser.add_argument(
        "--passthrough",
        action="store_true",
        help="Send live camera footage to Godot"
    )
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--camera", default="auto",
                        help="auto (prefers an iPhone on macOS), iphone, camera name, or numeric index")
    source.add_argument("--image", type=Path, help="process one image instead of the webcam")
    parser.add_argument("--list-cameras", action="store_true",
                        help="list macOS camera names and indices, then exit")
    parser.add_argument("--model", type=Path, default=DEFAULT_MODEL)
    parser.add_argument("--num-hands", type=positive_int, default=2)
    parser.add_argument("--mirror", action="store_true", help="flip input before inference")
    parser.add_argument("--no-preview", action="store_true", help="disable the preview window")
    parser.add_argument("--coordinates", choices=COORDINATE_SPACES, default="normalized",
                        help="coordinate units shown in the preview (press C to cycle)")
    parser.add_argument("--output", type=Path, help="write JSONL to a NEW file instead of stdout")
    parser.add_argument("--max-frames", type=positive_int, help="stop after this many webcam frames")
    parser.add_argument("--calibrate", action="store_true",
                        help="start baseline calibration after a 3-second countdown (also works with --no-preview)")
    args = parser.parse_args(argv)
    if args.calibrate and args.image:
        parser.error("--calibrate requires a live camera; omit --image")
    return args


def run(args) -> None:
    if not args.model.is_file():
        raise FileNotFoundError(
            f"Model not found: {args.model}. Run tracking/download_model.py first."
        )
    options = vision.HandLandmarkerOptions(
        base_options=python.BaseOptions(model_asset_path=str(args.model)),
        # Synchronous VIDEO mode also tracks sequential webcam frames, giving
        # exactly one result per submitted frame without callback races.
        running_mode=vision.RunningMode.IMAGE if args.image else vision.RunningMode.VIDEO,
        num_hands=args.num_hands,
        min_hand_detection_confidence=0.5,
        min_hand_presence_confidence=0.5,
        min_tracking_confidence=0.5,
    )
    with ExitStack() as stack:
        video_socket = None

        if args.passthrough:
            video_socket = socket.socket(
                socket.AF_INET, socket.SOCK_DGRAM
            )
            video_socket.setblocking(False)
            stack.callback(video_socket.close)

        landmarker = stack.enter_context(vision.HandLandmarker.create_from_options(options))
        if args.image:
            still = cv2.imread(str(args.image))
            if still is None:
                raise ValueError(f"Cannot read image: {args.image}")
        else:
            choice = resolve_camera(args.camera)
            print(f"Using camera {choice.index}: {choice.name}", file=sys.stderr)
            camera = cv2.VideoCapture(choice.index, choice.backend)
            stack.callback(camera.release)
            if not camera.isOpened():
                raise RuntimeError(
                    f"Cannot open {choice.name}. Check camera permissions or run --list-cameras."
                )
            if choice.is_iphone:
                print("For the widest iPhone view: macOS Video menu > turn Center Stage off > "
                      "hover the preview > choose 0.5x. OpenCV cannot switch lenses directly. "
                      "Calibrate after choosing the lens.", file=sys.stderr)
        output = stack.enter_context(args.output.open("x", encoding="utf-8")) if args.output else sys.stdout
        actions = deque()

        #listen for calibration commands from godot during live tracking
        control_socket = None
        calibration_request_id = ""

        if not args.image:
            control_socket = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            control_socket.bind(("127.0.0.1", 5008))
            #stop socket from blocking the hand tracking loop
            control_socket.setblocking(False)
            #close socket when tracking ends 
            stack.callback(control_socket.close)

        if not args.no_preview:
            stack.callback(cv2.destroyAllWindows)
            cv2.namedWindow(WINDOW_TITLE, cv2.WINDOW_NORMAL | cv2.WINDOW_KEEPRATIO)
            cv2.resizeWindow(WINDOW_TITLE, PREVIEW_WIDTH, PREVIEW_HEIGHT)

            def on_mouse(event, x, y, flags, userdata):
                if event == cv2.EVENT_LBUTTONUP:
                    action = preview_action_at(x, y)
                    if action and (action == "next_hand" or not args.image):
                        actions.append(action)

            cv2.setMouseCallback(WINDOW_TITLE, on_mouse)
        start_ns = time.monotonic_ns()
        previous_timestamp = -1
        frame_count = 0
        previous_frame_ms = None
        frame_times = deque(maxlen=30)
        coordinate_space = args.coordinates
        selected_hand = 0


        calibration = RelativeDepthCalibration(delay_ms=3000, sample_count=15)
        auto_calibrate = args.calibrate
        calibration_started = None


        while True:
            frame_start_ns = time.perf_counter_ns()
            if args.image:
                frame = still
            else:
                ok, frame = camera.read()
                if not ok:
                    raise RuntimeError("Camera stopped delivering frames. Check its connection and permissions.")
            if args.mirror:
                frame = cv2.flip(frame, 1)
            timestamp_ms = max((time.monotonic_ns() - start_ns) // 1_000_000,
                               previous_timestamp + 1)
            previous_timestamp = timestamp_ms
            # Send live camera footage to Godot.
            if video_socket is not None:
                height, width = frame.shape[:2]

                video_frame = cv2.resize(
                    frame,
                    (480, max(1, round(height * 480 / width)))
                )

                success, encoded = cv2.imencode(
                    ".jpg",
                    video_frame,
                    [cv2.IMWRITE_JPEG_QUALITY, 60]
                )

                if success and encoded.nbytes < 60000:
                    try:
                        video_socket.sendto(
                            encoded.tobytes(),
                            ("127.0.0.1", 5006)
                        )
                    except OSError:
                        pass

            rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
            image = mp.Image(image_format=mp.ImageFormat.SRGB, data=rgb)
            inference_start_ns = time.perf_counter_ns()
            result = (landmarker.detect(image) if args.image
                      else landmarker.detect_for_video(image, timestamp_ms))
            inference_ms = (time.perf_counter_ns() - inference_start_ns) / 1_000_000
            height, width = frame.shape[:2]
            record = extract_coordinates(result, width, height, timestamp_ms, args.mirror)

            #check for calibration commands without interupting hand tracking  
            while control_socket is not None:
                try:
                    packet, _ = control_socket.recvfrom(1024)
                except BlockingIOError:
                    break
                    #seperate calibration from its request ID
                command, _, request_id = packet.decode(
                    "utf-8", errors="replace"
                ).partition(":")

                #ignore repreated requests to prevent unwanted calibration resets
                if (
                    command == "calibrate"
                    and request_id
                    and request_id != calibration_request_id
                ):
                    calibration_request_id = request_id
                    actions.append("calibrate")
            while actions:
                #retrieve next action from the queue
                action = actions.popleft()

                if action == "calibrate":
                    #request automatic calibration, indicate calibration hasn't started, clear past calibration data
                    auto_calibrate = True
                    calibration_started = None
                    calibration.reset()
                #clear existing calibration data, cancel pending auto calibration, clear countdowns starting timestamp
                elif action == "reset":
                    calibration.reset()
                    auto_calibrate = False
                    calibration_started = None
                #switch to the next hand 
                elif action == "next_hand":
                    selected_hand += 1

            #Hand requiremnts (valid or not) for calibration to start
            hands = record.get("hands", [])
            valid_hand = False 

            #make sure 1 hand is detected and that the hand is valid (confidence, number of points, and all points are finite and within bounds)
            if len(hands) == 1:
                hand = hands[0]
                points = np.array([[landmark["normalized"]["x"], landmark["normalized"]["y"]] for landmark in hand["landmarks"]])                
                valid_hand = (hand["handedness_score"] >= 0.7 and len(points) == 21 
                    and np.all(np.isfinite(points)) and np.all((0 <= points) & (points <= 1)))

            #Countdown
            if auto_calibrate:
                #check if hand is valid
                if not valid_hand:
                    #reset calibration if countdown already started
                    if calibration_started is not None:
                        calibration.reset()

                    #allow countdown to restart when a valid hand is detected
                    calibration_started = None

                #start countdown if calid hand is present and calibration hasn't started yet
                elif calibration_started is None:
                    calibration.request(timestamp_ms)
                    calibration_started = timestamp_ms

            #update calibration using the current frames hand data
            calibration.update(record)  

            #get current calibration info and state
            calibration_info = record["depth_calibration"] 
            #include request ID so Godot can acknowlege the response
            calibration_info["request_id"] = calibration_request_id
            #calculate the remaining countdown time for the godot interface
            calibration_info["countdown_ms"] = 0

            if calibration_info["state"] == "countdown" and calibration_started is not None:
                calibration_info["countdown_ms"] = max(
                    0, 3000 - (timestamp_ms - calibration_started)
                )

            #stop once calibraction is successful
            if calibration_info["state"] == "calibrated":
                #check at least one detected hand is calibrated
                if any(hand.get("calibrated_depth", {}).get("status") == "calibrated" for hand in hands):
                   #stop auto calibration and reset countdown (prevents unwanted resets )
                    auto_calibrate = False
                
            
            record["timing"] = {
                "inference_ms": inference_ms,
                "processing_ms": (time.perf_counter_ns() - frame_start_ns) / 1_000_000,
            }
            print(json.dumps(record, separators=(",", ":"), allow_nan=False),
                  file=output, flush=True)
            frame_count += 1
            if not args.no_preview:
                # Redraw a still image from a copy when switching coordinate units.
                while True:
                    if args.image:
                        while actions:
                            if actions.popleft() == "next_hand":
                                selected_hand += 1
                    preview = create_preview(frame.copy(), record, coordinate_space,
                                             previous_frame_ms, frame_times,
                                             calibration_enabled=not args.image,
                                             selected_hand=selected_hand)
                    cv2.imshow(WINDOW_TITLE, preview)
                    # Poll still images too so mouse clicks redraw immediately.
                    key = cv2.waitKey(30 if args.image else 1) & 0xFF
                    if key == ord("c"):
                        coordinate_space = COORDINATE_SPACES[
                            (COORDINATE_SPACES.index(coordinate_space) + 1) % len(COORDINATE_SPACES)
                        ]
                        if args.image:
                            continue
                    if key == 9:  # Tab
                        selected_hand += 1
                        if args.image:
                            continue
                    if not args.image and key in (ord("k"), ord("r")):
                        actions.append("calibrate" if key == ord("k") else "reset")
                    if args.image and key == 255 and cv2.getWindowProperty(
                        WINDOW_TITLE, cv2.WND_PROP_VISIBLE
                    ) >= 1:
                        continue
                    break
                if key in (ord("q"), 27) or cv2.getWindowProperty(
                    WINDOW_TITLE, cv2.WND_PROP_VISIBLE
                ) < 1:
                    break
            if not args.image:
                previous_frame_ms = (time.perf_counter_ns() - frame_start_ns) / 1_000_000
                frame_times.append(previous_frame_ms)
            if args.image or (args.max_frames and frame_count >= args.max_frames):
                break


def main(argv=None) -> int:
    args = parse_args(argv)
    try:
        if args.list_cameras:
            cameras = list_cameras()
            for camera in cameras:
                suffix = " (iPhone)" if camera.is_iphone else " (Desk View)" if camera.is_desk_view else ""
                print(f"{camera.index}: {camera.name}{suffix}")
            if not cameras:
                print("No cameras were reported by macOS. Connect your iPhone or webcam and try again.")
            return 0
        run(args)
    except KeyboardInterrupt:
        return 0
    except (OSError, ValueError, RuntimeError, cv2.error) as exc:
        print(f"Hand tracking error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
