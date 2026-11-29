"""Stream MediaPipe hand tracking to Godot over UDP.

Runs tracking/hand_tracking.py as a subprocess, reads its JSONL frames and
sends one packet per frame to scripts/udp_receiver.gd:

    {"hands": [{"handedness": "Left" | "Right",   # the user's own hand
                "position": [right, up, forward],
                "orientation": {"x": [...], "y": [...], "z": [...]},
                "landmarks": [[x, y, z] * 21]}]}

Position and the palm axes in orientation are egocentric: [right, up, forward]
from the user's point of view. Palm axes: x from the pinky knuckle toward the
index knuckle, y from the wrist toward the fingers, z the palm normal.
Landmarks are the 21 hand points in those palm axes, wrist at the origin and
in units of palm length, so Godot can pose the fingers independently of where
the hand is. They come from MediaPipe's image landmarks (pixel x and y plus
its relative depth), not its metric world landmarks: from overhead the world
landmarks often tilt the whole hand by tens of degrees.

--view says where the camera is. "overhead" (default) looks down at the desk
with the user at the top of the image, as macOS Desk View or a camera above
the screen does. "front" faces the user like a normal webcam.

Any argument this script does not recognise (for example --calibrate,
--mirror or --no-preview) is forwarded to hand_tracking.py.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import socket
import subprocess
import sys

import numpy as np

PROJECT_ROOT = Path(__file__).resolve().parent.parent
HAND_TRACKING = PROJECT_ROOT / "tracking" / "hand_tracking.py"

# Image offset from the centre (0..1 units) and calibrated depth change ratio
# (fraction of baseline distance) to Godot units.
IMAGE_SCALE_X = 3.70
IMAGE_SCALE_Y = 2.08
DEPTH_SCALE = 4.694

# MediaPipe camera axes are image right, image down and away from the camera.
# Each view maps a vector in those axes to the user's [right, up, forward].
VIEWS = {
    # Camera looks down at the hands from in front, user at the top of the
    # image: image down is forward and toward the camera is up.
    "overhead": lambda v: [-v[0], -v[2], v[1]],
    # Camera faces the user: image left is the user's right.
    "front": lambda v: [-v[0], -v[1], -v[2]],
}
# MediaPipe labels hands as if the image were a mirrored selfie. That holds
# when the palms face an unmirrored camera, but not when it sees the backs of
# the hands from above.
SWAPS_LABELS_UNMIRRORED = {"overhead": False, "front": True}

# One Euro filter for finger landmarks: heavy smoothing when still, little lag
# when moving. Cutoffs in Hz; speed in palm lengths per second.
FILTER_MIN_CUTOFF = 1.5
FILTER_BETA = 2.0
FILTER_D_CUTOFF = 1.0
# Restart a hand's filter after it has been missing this long.
FILTER_RESET_MS = 250


class OneEuroFilter:
    """Casiez et al., "1 Euro Filter" (CHI 2012), on numpy arrays."""

    def __init__(self, min_cutoff=FILTER_MIN_CUTOFF, beta=FILTER_BETA,
                 d_cutoff=FILTER_D_CUTOFF):
        self.min_cutoff, self.beta, self.d_cutoff = min_cutoff, beta, d_cutoff
        self.value = self.speed = self.timestamp_ms = None

    @staticmethod
    def _alpha(cutoff, dt):
        tau = 1.0 / (2.0 * np.pi * cutoff)
        return 1.0 / (1.0 + tau / dt)

    def __call__(self, value: np.ndarray, timestamp_ms: float) -> np.ndarray:
        if (self.value is None or timestamp_ms <= self.timestamp_ms
                or timestamp_ms - self.timestamp_ms > FILTER_RESET_MS):
            self.value, self.speed = value, np.zeros_like(value)
            self.timestamp_ms = timestamp_ms
            return value
        dt = (timestamp_ms - self.timestamp_ms) / 1000.0
        self.timestamp_ms = timestamp_ms
        a_d = self._alpha(self.d_cutoff, dt)
        self.speed = a_d * (value - self.value) / dt + (1 - a_d) * self.speed
        cutoff = self.min_cutoff + self.beta * np.abs(self.speed)
        a = self._alpha(cutoff, dt)
        self.value = a * value + (1 - a) * self.value
        return self.value


def normalize_vector(v):
    length = np.linalg.norm(v)
    if length < 0.000001:
        return None
    return v / length


def image_points(landmarks, width: int, height: int, mirrored: bool) -> np.ndarray:
    """21 landmarks in pixels with true proportions: MediaPipe's normalized z
    is wrist-relative depth on the same scale as x. A mirrored input is
    flipped back to its real shape."""
    flip_x = -1.0 if mirrored else 1.0
    return np.array([
        [flip_x * float(p["normalized"]["x"]) * width, float(p["normalized"]["y"]) * height,
         float(p["normalized"]["z"]) * width]
        for p in landmarks
    ], dtype=float)


def palm_axes(points: np.ndarray) -> np.ndarray | None:
    """Rows: palm x (pinky to index knuckle), y (toward the fingers) and z
    (normal). models/hands/ManoHand.gd builds the model's palm the
    same way, so the two can be lined up. None for degenerate input."""
    wrist, index, middle, pinky = points[0], points[5], points[9], points[17]
    normal = normalize_vector(np.cross(index - wrist, pinky - wrist))
    across = None if normal is None else normalize_vector(index - pinky)
    if across is None:
        return None
    across = normalize_vector(across - np.dot(across, normal) * normal)
    if across is None:
        return None
    along = normalize_vector(np.cross(normal, across))
    if along is None:
        return None
    if np.dot(along, middle - wrist) < 0:
        across, along = -across, -along
    return np.array([across, along, normal])


def physical_handedness(label: str, mirrored: bool, view: str) -> str:
    """The user's own hand, given MediaPipe's label."""
    if SWAPS_LABELS_UNMIRRORED[view] != mirrored:
        return {"Left": "Right", "Right": "Left"}.get(label, label)
    return label


def hand_packet(hand: dict, width: int, height: int, mirrored: bool = False,
                view: str = "overhead", smooth=None,) -> dict | None:
    """smooth, if given, filters the palm-relative landmarks: (array) -> array."""
    to_user = VIEWS[view]
    points = image_points(hand["landmarks"], width, height, mirrored)
    axes = palm_axes(points)
    palm_length = np.linalg.norm(points[9] - points[0])
    if axes is None or palm_length < 0.000001:
        return None

    wrist = hand["landmarks"][0]["normalized"]
    image_x = (1.0 - wrist["x"]) if mirrored else wrist["x"]
    depth_ratio = hand.get("calibrated_depth", {}).get("depth_change_ratio")
    position = [image_x, wrist["y"], depth_ratio] 

    #get the index finger position (landmark 8) - used for cursor position in Godot
    index_tip = hand["landmarks"][8]["normalized"]
    #correct horizontal coordinated if campera is mirrored 
    #following same aproach used for the writst
    cursor_x = (1.0 - index_tip["x"]) if mirrored else index_tip["x"]
    cursor_y = index_tip["y"]


    local = (points - points[0]) @ axes.T / palm_length
    if smooth is not None:
        local = smooth(local)
    return {
        "handedness": physical_handedness(hand["handedness"], mirrored, view),
        "position": [float(v) if v is not None else None for v in position],
        "orientation": {key: [float(v) for v in to_user(axis)]
                        for key, axis in zip("xyz", axes)},
        "landmarks": [[round(float(v), 5) for v in point] for point in local],
        "cursor_position": [float(cursor_x), float(cursor_y)]
    }


def parse_args(argv=None):
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--view", choices=sorted(VIEWS), default="overhead",
                        help="camera placement (default: overhead)")
    parser.add_argument("--host", default="127.0.0.1", help="Godot UDP host")
    parser.add_argument("--port", type=int, default=5005, help="Godot UDP port")
    parser.add_argument("--camera", default="auto",
                        help="passed to hand_tracking.py (auto, iphone, name or index)")
    parser.add_argument("--verbose", action="store_true",
                        help="print each hand's position to stderr")
    return parser.parse_known_args(argv)


def main(argv=None) -> int:
    args, tracking_args = parse_args(argv)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    filters = {"Left": OneEuroFilter(), "Right": OneEuroFilter()}
    process = subprocess.Popen(
        [sys.executable, str(HAND_TRACKING), "--camera", args.camera, *tracking_args],
        stdout=subprocess.PIPE, text=True, bufsize=1,
    )
    try:
        for line in process.stdout:
            try:
                record = json.loads(line)
                mirrored = bool(record.get("mirrored", False))
                timestamp = float(record["timestamp_ms"])
                packets = []
                for hand in record.get("hands", []):
                    label = physical_handedness(hand["handedness"], mirrored, args.view)
                    smoother = filters.get(label)
                    packet = hand_packet(
                        hand, record["image_width"], record["image_height"], mirrored, args.view,
                        None if smoother is None else (lambda x, f=smoother: f(x, timestamp)))
                    if packet:
                        packets.append(packet)
            except (json.JSONDecodeError, KeyError, IndexError, TypeError, ValueError):
                continue

            #get calibration info needed by Godot interface
            calibration = record.get("depth_calibration", {})
            hands = record.get("hands", [])

            #create seperate status packet form the hand tracking 
            status = {
                "request_id": calibration.get("request_id", ""),
                "hand_detected": len(hands) > 0,
                "calibration_state": calibration.get("state", "uncalibrated"),
                "countdown_ms": calibration.get("countdown_ms", 0),
                "calibration_message": calibration.get("message", ""),
                "valid_depth": any(
                    hand.get("calibrated_depth", {}).get("status") == "calibrated"
                    for hand in hands
                )
                
            }
            #send calibration status even when no hands are detected
            sock.sendto(
                json.dumps(status).encode("utf-8"),
                (args.host, 5007)
            )
            if not packets:
                continue
            sock.sendto(json.dumps({"hands": packets}).encode("utf-8"),
                        (args.host, args.port))
            if args.verbose:
                for packet in packets:
                    right, up, forward = packet["position"]
                    print(f"{packet['handedness']:>5}: right={right:+.2f} up={up:+.2f} "
                          f"forward={forward:+.2f}", file=sys.stderr)
    except KeyboardInterrupt:
        pass
    finally:
        process.terminate()
        process.wait()
        sock.close()
    return process.returncode or 0


if __name__ == "__main__":
    raise SystemExit(main())
