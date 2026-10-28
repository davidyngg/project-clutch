"""Extract hand coordinates from a webcam or image using MediaPipe Tasks."""

from __future__ import annotations

import argparse
from collections import deque
from contextlib import ExitStack
import json
from pathlib import Path
import sys
import time

import cv2
import mediapipe as mp
from depth_tracking import estimate_depth, DepthTracker
from mediapipe.tasks import python
from mediapipe.tasks.python import vision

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
WINDOW_TITLE = "Hand tracking - Q: quit | C: coordinate units"
COORDINATE_SPACES = ("normalized", "pixel", "world_meters")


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
        cv2.putText(frame, hand["handedness"], (x, max(20, y - 15)),
                    cv2.FONT_HERSHEY_SIMPLEX, 0.7, (255, 255, 255), 2)


def create_preview(frame, record: dict, coordinate_space: str,
                   previous_frame_ms: float | None, frame_times) -> object:
    """Keep coordinate tables beside the image so they do not obscure hands."""
    draw_landmarks(frame, record)
    scale = min(1.0, 960 / frame.shape[1], 720 / frame.shape[0])
    if scale < 1:
        frame = cv2.resize(frame, None, fx=scale, fy=scale)
    header_height, panel_width, panel_height = 110, 410, 590
    hand_count = len(record["hands"])
    columns = min(2, max(1, hand_count))
    panel_rows = max(1, (hand_count + columns - 1) // columns)
    body_height = max(frame.shape[0], panel_rows * panel_height)
    preview = cv2.copyMakeBorder(
        frame, header_height, body_height - frame.shape[0] + 45,
        0, columns * panel_width, cv2.BORDER_CONSTANT, value=(25, 25, 25),
    )

    def text(line, x, y, color=(225, 225, 225), size=0.48):
        cv2.putText(preview, line, (x, y), cv2.FONT_HERSHEY_SIMPLEX,
                    size, color, 1, cv2.LINE_AA)

    timing = record["timing"]
    text(f"Model: {timing['inference_ms']:.2f} ms  |  "
         f"Capture + processing: {timing['processing_ms']:.2f} ms", 15, 25, size=0.6)
    loop_label = "warming up" if previous_frame_ms is None else f"{previous_frame_ms:.2f} ms"
    fps_label = f"{1000 * len(frame_times) / sum(frame_times):.1f}" if frame_times else "--"
    text(f"Previous full frame: {loop_label}  |  FPS (last 30): {fps_label}  |  "
         f"Hands: {hand_count}", 15, 53)
    text("Full frame includes capture, model, JSON output, drawing and display wait.", 15, 77)
    text("C: cycle normalized / pixels / meters    Q or Escape: quit", 15, 99)

    units = {
        "normalized": "Normalized XYZ (z relative to wrist)",
        "pixel": "Image pixels XY (origin: top left)",
        "world_meters": "World XYZ meters (hand-centered)",
    }
    if not record["hands"]:
        text("No hands detected", frame.shape[1] + 15, header_height + 35)
    for hand_index, hand in enumerate(record["hands"]):
        x = frame.shape[1] + (hand_index % columns) * panel_width + 15
        y = header_height + (hand_index // columns) * panel_height + 28
        text(f"{hand['handedness']} hand  |  label confidence "
             f"{hand['handedness_score']:.1%}", x, y, (80, 220, 80))
        text(units[coordinate_space], x, y + 25, size=0.43)
        text("ID  Joint", x, y + 54)
        for column, axis in enumerate(("x", "y", "z")):
            if axis == "z" and coordinate_space == "pixel":
                continue
            text(axis.upper(), x + 215 + column * 62, y + 54)
        for point in hand["landmarks"]:
            row_y = y + 80 + point["index"] * 23
            name = point["name"].replace("_finger", "")
            text(f"{point['index']:02d}  {name}", x, row_y, size=0.43)
            for column, (axis, value) in enumerate(point[coordinate_space].items()):
                label = f"{value:.1f}" if coordinate_space == "pixel" else f"{value:.3f}"
                text(label, x + 200 + column * 62, row_y, size=0.4)
    text("Label confidence measures left/right classification. Assess landmark alignment visually.",
         15, preview.shape[0] - 16, size=0.43)
    return preview


def positive_int(value: str) -> int:
    number = int(value)
    if number < 1:
        raise argparse.ArgumentTypeError("must be at least 1")
    return number


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--camera", type=int, default=0, help="camera index (default: 0)")
    source.add_argument("--image", type=Path, help="process one image instead of the webcam")
    parser.add_argument("--model", type=Path, default=DEFAULT_MODEL)
    parser.add_argument("--num-hands", type=positive_int, default=2)
    parser.add_argument("--mirror", action="store_true", help="flip input before inference")
    parser.add_argument("--no-preview", action="store_true", help="disable the preview window")
    parser.add_argument("--coordinates", choices=COORDINATE_SPACES, default="normalized",
                        help="coordinate units shown in the preview (press C to cycle)")
    parser.add_argument("--output", type=Path, help="write JSONL to a NEW file instead of stdout")
    parser.add_argument("--max-frames", type=positive_int, help="stop after this many webcam frames")
    return parser.parse_args(argv)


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
        landmarker = stack.enter_context(vision.HandLandmarker.create_from_options(options))
        if args.image:
            still = cv2.imread(str(args.image))
            if still is None:
                raise ValueError(f"Cannot read image: {args.image}")
        else:
            camera = cv2.VideoCapture(args.camera)
            stack.callback(camera.release)
            if not camera.isOpened():
                raise RuntimeError(
                    f"Cannot open camera {args.camera}. Check camera permissions or use --camera 1."
                )
        output = stack.enter_context(args.output.open("x", encoding="utf-8")) if args.output else sys.stdout
        if not args.no_preview:
            stack.callback(cv2.destroyAllWindows)
        start_ns = time.monotonic_ns()
        previous_timestamp = -1
        frame_count = 0
        previous_frame_ms = None
        frame_times = deque(maxlen=30)
        coordinate_space = args.coordinates

        depth_tracker = DepthTracker()
        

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
            rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
            image = mp.Image(image_format=mp.ImageFormat.SRGB, data=rgb)
            inference_start_ns = time.perf_counter_ns()
            result = (landmarker.detect(image) if args.image
                      else landmarker.detect_for_video(image, timestamp_ms))
            inference_ms = (time.perf_counter_ns() - inference_start_ns) / 1_000_000
            height, width = frame.shape[:2]
            record = extract_coordinates(result, width, height, timestamp_ms, args.mirror)

                        
            for hand in record["hands"]:
                landmarks = [
                    point["normalized"]
                    for point in hand["landmarks"]
                ]

                # Estimate apparent hand size.
                current_depth = estimate_depth(landmarks)

                # Smooth the measurement and detect direction.
                movement = depth_tracker.update(current_depth)

                # Relative scale: 1.0 is the starting position.
                relative_depth = depth_tracker.get_relative_depth()
                

                # Store data for eventual Godot integration.
                hand["relative_depth"] = relative_depth
                hand["depth_movement"] = movement
                hand["depth_measurement"] = current_depth

                

            if not record["hands"]:
                depth_tracker = DepthTracker()


                            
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
                    preview = create_preview(frame.copy(), record, coordinate_space,
                                             previous_frame_ms, frame_times)
                    cv2.imshow(WINDOW_TITLE, preview)
                    key = cv2.waitKey(0 if args.image else 1) & 0xFF
                    if key == ord("c"):
                        coordinate_space = COORDINATE_SPACES[
                            (COORDINATE_SPACES.index(coordinate_space) + 1) % len(COORDINATE_SPACES)
                        ]
                        if args.image:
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
        run(args)
    except KeyboardInterrupt:
        return 0
    except (OSError, ValueError, RuntimeError, cv2.error) as exc:
        print(f"Hand tracking error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
