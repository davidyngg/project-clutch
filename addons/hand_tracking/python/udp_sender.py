"""Stream MediaPipe hand tracking to Godot over UDP.

Runs hand_tracking.py as a subprocess (or replays frames it
recorded), reads its JSONL frames and sends one packet per frame to
scripts/udp_receiver.gd:

    {"hands": [{"handedness": "Left" | "Right",   # the user's own hand
                "position": [right, up, forward],
                "points": [[right, up, forward] * 21]}]}

Everything is egocentric: [right, up, forward] from the user's point of
view. "points" are the 21 MediaPipe hand joints with the wrist at the origin,
in units of palm length (wrist to middle knuckle). Godot turns each hand
model to match the palm and aims each finger bone along its segment.

How the points are made (--fit):
  hybrid (default): the palm's rotation comes straight from MediaPipe's own
      3D hand (image x, y and its image depth), as the original version did,
      which keeps rotation steady. Once your palm's shape is known, the image
      fine-tunes that rotation by up to 15 degrees (--palm-refine; 0 turns
      it off). The fingers are then fitted to the camera image with a
      jointed hand (hand_fit.py: real joint limits, hinge
      joints, a thumb that curls in one plane), MediaPipe's depth guiding them
      toward or away from the camera.
  direct: MediaPipe's 3D hand as it is (the original version's points).
  model: palm and fingers both fitted to the image (hand_fit.py).
The points are then smoothed with a One Euro filter.

--view says where the camera is. "overhead" (default) looks down at the desk
with the user at the top of the image, as macOS Desk View or a camera above
the screen does. "front" faces the user like a normal webcam.

--replay FILE streams frames recorded with --record (or made from a video by
tools/extract_clip.py) at their original speed instead of using a camera.

Your hand's measured proportions (palm shape, bone lengths) are saved to
runtime/hand_profile.json and loaded at the next start, so the hand is right
from the first frame. Laying the hand flat or pressing K re-measures it;
--no-hand-profile starts from the default hand and saves nothing. Replays
neither load nor save it unless --hand-profile is given.

Any argument this script does not recognise (for example --calibrate,
--mirror or --no-preview) is forwarded to hand_tracking.py.
"""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time

import numpy as np

if __package__:
    from .control import control_port
    from .hand_fit import HandFitter, palm_frame
else:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    from control import control_port
    from hand_fit import HandFitter, palm_frame

HAND_TRACKING = Path(__file__).resolve().parent / "hand_tracking.py"
# Per-user files (environments, weights, your hand) live in the addon's
# runtime/ folder, which is not committed. HAND_TRACKING_RUNTIME overrides it.
RUNTIME_DIR = Path(os.environ.get("HAND_TRACKING_RUNTIME")
                   or Path(__file__).resolve().parent.parent / "runtime")
HAND_PROFILE = RUNTIME_DIR / "hand_profile.json"
PROFILE_SAVE_S = 2.0   # save a changed hand profile at most this often

# Image offset from the centre (0..1 units) and depth change ratio (fraction
# of the baseline distance) to Godot units.
IMAGE_SCALE_X = 8.0
IMAGE_SCALE_Y = 6.0
DEPTH_SCALE = 4.0

# MediaPipe camera axes are image right, image down and away from the camera.
# Each view maps a vector in those axes to the user's [right, up, forward].
# Both are reflections (the camera sees the user's space mirrored back), and
# Godot's [right, up, forward] axes are left-handed in the same way, so the
# hand keeps its handedness end to end.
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

# One Euro filters (heavy smoothing when still, little lag when moving) for
# the hand's output, in three parts so that one moving does not let the
# others' noise through: the finger joints in the palm's own axes (speed in
# palm lengths per second), the palm's rotation (as a quaternion, speed in
# quaternion units per second, about half a radian per second), and the
# hand's position (speed in Godot units per second). Cutoffs in Hz.
FILTER_MIN_CUTOFF = 1.5
FILTER_BETA = 3.0
ROTATION_MIN_CUTOFF = 2.0
ROTATION_BETA = 2.0
POSITION_MIN_CUTOFF = 2.0
POSITION_BETA = 20.0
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


class HandSmoother:
    """Smooths one hand's output: finger joints relative to the palm, the
    palm's rotation and the hand's position, each with its own One Euro
    filter."""

    def __init__(self):
        self.local = OneEuroFilter(FILTER_MIN_CUTOFF, FILTER_BETA)
        self.rotation = OneEuroFilter(ROTATION_MIN_CUTOFF, ROTATION_BETA)
        self.position = OneEuroFilter(POSITION_MIN_CUTOFF, POSITION_BETA)
        self._last_q = None

    def __call__(self, points: np.ndarray, position: np.ndarray, timestamp_ms: float):
        rot = palm_frame(points)
        q = _quaternion(rot)
        if self._last_q is not None and q @ self._last_q < 0.0:
            q = -q  # same rotation; keep the filter on one side
        q = self.rotation(q, timestamp_ms)
        q = q / max(np.linalg.norm(q), 1e-9)
        self._last_q = q
        smooth_rot = _rotation_from_quaternion(q)
        local = self.local(points @ rot, timestamp_ms)
        return local @ smooth_rot.T, self.position(np.asarray(position, dtype=float), timestamp_ms)


def _quaternion(m: np.ndarray) -> np.ndarray:
    """(w, x, y, z) of a rotation matrix."""
    w = np.sqrt(max(0.0, 1.0 + m[0, 0] + m[1, 1] + m[2, 2])) / 2.0
    x = np.copysign(np.sqrt(max(0.0, 1.0 + m[0, 0] - m[1, 1] - m[2, 2])) / 2.0, m[2, 1] - m[1, 2])
    y = np.copysign(np.sqrt(max(0.0, 1.0 - m[0, 0] + m[1, 1] - m[2, 2])) / 2.0, m[0, 2] - m[2, 0])
    z = np.copysign(np.sqrt(max(0.0, 1.0 - m[0, 0] - m[1, 1] + m[2, 2])) / 2.0, m[1, 0] - m[0, 1])
    q = np.array([w, x, y, z])
    return q / np.linalg.norm(q)


def _rotation_from_quaternion(q: np.ndarray) -> np.ndarray:
    w, x, y, z = q
    return np.array([
        [1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
        [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
        [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)],
    ])


def image_points(landmarks, width: int, height: int, mirrored: bool) -> np.ndarray:
    """21 x 2 landmarks in pixels (x right, y down). A mirrored input is
    flipped back to its real shape."""
    flip_x = -1.0 if mirrored else 1.0
    return np.array([
        [flip_x * float(p["normalized"]["x"]) * width, float(p["normalized"]["y"]) * height]
        for p in landmarks
    ], dtype=float)


def world_points(landmarks, mirrored: bool) -> np.ndarray:
    """21 landmarks in MediaPipe's hand-centered metric 3D space (meters,
    same camera axes as image_points: +x right, +y down, +z away)."""
    flip_x = -1.0 if mirrored else 1.0
    return np.array([
        [flip_x * float(p["world_meters"]["x"]), float(p["world_meters"]["y"]),
         float(p["world_meters"]["z"])]
        for p in landmarks
    ], dtype=float)


def physical_handedness(label: str, mirrored: bool, view: str) -> str:
    """The user's own hand, given MediaPipe's label."""
    if SWAPS_LABELS_UNMIRRORED[view] != mirrored:
        return {"Left": "Right", "Right": "Left"}.get(label, label)
    return label


class HandednessTracker:
    """Stabilize MediaPipe's Left/Right label using wrist continuity so a
    single rotating hand doesn't flicker between Left and Right."""

    def __init__(self, max_dist: float = 0.15, max_gap_ms: float = 400.0,
                 override_confidence: float = 0.92):
        self._max_dist = max_dist
        self._max_gap_ms = max_gap_ms
        self._override_confidence = override_confidence
        self._last: dict[str, tuple[np.ndarray, float]] = {}

    def resolve(self, hands: list[dict], timestamp_ms: float,
                mirrored: bool, view: str) -> list[tuple[dict, str]]:
        """Returns (hand_dict, resolved_label) pairs."""
        self._last = {
            k: v for k, v in self._last.items()
            if 0 <= timestamp_ms - v[1] <= self._max_gap_ms
        }
        resolved: list[tuple[dict, str]] = []
        used: set[str] = set()
        for hand in hands:
            raw_label = physical_handedness(hand["handedness"], mirrored, view)
            score = float(hand.get("handedness_score", 1.0))
            wrist = hand["landmarks"][0]["normalized"]
            pos = np.array([1.0 - wrist["x"] if mirrored else wrist["x"], wrist["y"]])
            label = raw_label
            # If only one hand is visible (or raw_label is low confidence) and
            # it sits right where the other label was just tracked, keep the
            # tracked identity instead of teleporting hands in Godot.
            if score < self._override_confidence or len(hands) == 1:
                best_k, best_d = None, self._max_dist
                for k, (prev_pos, _) in self._last.items():
                    if k in used:
                        continue
                    d = float(np.linalg.norm(pos - prev_pos))
                    if d < best_d:
                        best_k, best_d = k, d
                if best_k is not None and (best_k == raw_label or score < self._override_confidence):
                    label = best_k
            if label in used:
                label = {"Left": "Right", "Right": "Left"}.get(label, label)
            used.add(label)
            self._last[label] = (pos, timestamp_ms)
            resolved.append((hand, label))
        return resolved


FIT_MODES = ("hybrid", "direct", "model")


def direct_points(img: np.ndarray, depth: np.ndarray) -> np.ndarray | None:
    """MediaPipe's own 3D hand: image x and y with its image depth (same
    pixel scale) for z, wrist at the origin, in palm lengths. Camera axes."""
    pts = np.column_stack([img, depth])
    if not np.isfinite(pts).all():
        return None
    pts = pts - pts[0]
    length = np.linalg.norm(pts[9])
    return None if length < 1e-6 else pts / length


class PacketBuilder:
    """Tracker frames in, Godot packets out. Keeps per-hand state (the hand
    fit, its proportions and smoothing) between frames."""

    def __init__(self, view: str = "overhead", fit: str = os.environ.get("CLUTCH_FIT", "hybrid")):
        if fit not in FIT_MODES:
            raise ValueError(f"fit must be one of {FIT_MODES}")
        self.view = view
        # See --fit in the module docstring. CLUTCH_FIT in the environment
        # sets the default (for the evaluation scripts).
        self.fit = fit
        self.to_user = VIEWS[view]
        self.fitters = {"Left": HandFitter(False), "Right": HandFitter(True)}
        self.filters = {"Left": HandSmoother(), "Right": HandSmoother()}
        self.handedness = HandednessTracker()
        self._baselines: dict[str, float] = {}
        self.messages: list[str] = []

    def process(self, record: dict) -> list[dict]:
        mirrored = bool(record.get("mirrored", False))
        timestamp = float(record["timestamp_ms"])
        width, height = record["image_width"], record["image_height"]
        packets = []
        for hand, label in self.handedness.resolve(record.get("hands", []), timestamp,
                                                   mirrored, self.view):
            fitter = self.fitters.get(label)
            if fitter is None:
                continue
            img = image_points(hand["landmarks"], width, height, mirrored)
            depth = np.array([float(p["normalized"]["z"]) * width for p in hand["landmarks"]])
            # A new depth baseline (K in the tracker) means the hand was just
            # held flat: capture its proportions too.
            baseline = hand.get("calibrated_depth", {}).get("baseline_timestamp_ms")
            if baseline is not None and self._baselines.get(label) != baseline:
                self._baselines[label] = baseline
                refused = fitter.calibrate(img, depth)
                self.messages.append(
                    f"Kept {label.lower()} hand proportions ({refused}); they are also measured "
                    "automatically whenever the hand lies flat." if refused
                    else f"Captured {label.lower()} hand proportions.")
            world = world_points(hand["landmarks"], mirrored)
            mistaken = physical_handedness(hand.get("handedness", label), mirrored, self.view) != label
            if mistaken and self.fit == "model":
                # MediaPipe took this hand for the other one. In the image the
                # two only differ by depth, so its depth cues come out mirrored.
                depth, world[:, 2] = -depth, -world[:, 2]
            if mistaken and self.fit == "hybrid" and fitter.palm_pose is not None:
                # MediaPipe took this hand for the other one (a flicker of a
                # few frames): its depth is unreliable then, mirrored or not.
                # Follow the palm in the image from the last frame instead.
                points = fitter.fit(img, None, timestamp, None)
                position = self._direct_position(hand, mirrored)
            elif self.fit == "model":
                points = fitter.fit(img, world, timestamp, depth)
                position = self._position(hand, fitter, mirrored)
            elif self.fit == "direct":
                points = direct_points(img, depth)
                position = self._direct_position(hand, mirrored)
            else:
                direct = direct_points(img, depth)
                points = None if direct is None else fitter.fit(
                    img, world, timestamp, depth, palm_rot=palm_frame(direct))
                position = self._direct_position(hand, mirrored)
            if points is None:
                continue
            points, position = self.filters[label](points, np.array(position, dtype=float), timestamp)
            packets.append({
                "handedness": label,
                "position": [float(v) for v in position],
                "points": [[round(float(v), 5) for v in self.to_user(p)] for p in points],
            })
        return packets

    def _direct_position(self, hand: dict, mirrored: bool):
        wrist = hand["landmarks"][0]["normalized"]
        image_x = (1.0 - wrist["x"]) if mirrored else wrist["x"]
        # Farther from the camera is positive; uncalibrated hands keep their
        # depth (the tracker's K calibrates it).
        ratio = hand.get("calibrated_depth", {}).get("depth_change_ratio")
        return self.to_user([
            (image_x - 0.5) * IMAGE_SCALE_X,
            (wrist["y"] - 0.5) * IMAGE_SCALE_Y,
            0.0 if ratio is None else float(ratio) * DEPTH_SCALE,
        ])

    def _position(self, hand: dict, fitter: HandFitter, mirrored: bool):
        wrist = hand["landmarks"][0]["normalized"]
        image_x = (1.0 - wrist["x"]) if mirrored else wrist["x"]
        # Distance from the camera: how big the fitted hand looks against
        # its size when its proportions were captured (hand flat on the
        # desk, or K). Farther from the camera is positive.
        depth = 0.0
        if fitter.reference_scale and fitter.scale:
            depth = fitter.reference_scale / fitter.scale - 1.0
        return self.to_user([
            (image_x - 0.5) * IMAGE_SCALE_X,
            (wrist["y"] - 0.5) * IMAGE_SCALE_Y,
            depth * DEPTH_SCALE,
        ])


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
    parser.add_argument("--record", type=Path,
                        help="also save the tracker's raw frames to this NEW .jsonl file, "
                             "to replay a session when debugging")
    parser.add_argument("--replay", type=Path,
                        help="stream frames from a recorded .jsonl file instead of a camera")
    parser.add_argument("--loop", action="store_true", help="with --replay, start over at the end")
    parser.add_argument("--fit", choices=FIT_MODES, default="hybrid",
                        help="how the hand points are made (default: hybrid; see above)")
    parser.add_argument("--palm-refine", type=float, default=None, metavar="DEGREES",
                        help="hybrid: how far the image may fine-tune MediaPipe's palm rotation "
                             "(default: hand_fit.REFINE_MAX_DEG; 0 turns it off)")
    parser.add_argument("--hand-profile", type=Path, default=None, metavar="FILE",
                        help=f"where your measured hand is saved and loaded from "
                             f"(default: {HAND_PROFILE.name} next to this script; "
                             f"replays use it only when this is given)")
    parser.add_argument("--no-hand-profile", action="store_true",
                        help="start from the default hand and save nothing")
    return parser.parse_known_args(argv)


def load_hand_profile(builder: "PacketBuilder", path: Path) -> list[str]:
    """Give each hand its saved proportions. Returns messages for the user."""
    if not path.exists():
        return [f"No saved hand yet ({path.name}); lay your hand flat or press K to measure it."]
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        hands = data["hands"]
    except (OSError, json.JSONDecodeError, KeyError, TypeError) as error:
        return [f"Ignored saved hand {path} ({error})."]
    messages = []
    for label, fitter in builder.fitters.items():
        if label not in hands:
            continue
        refused = fitter.load_profile(hands[label])
        messages.append(f"Loaded your {label.lower()} hand from {path.name}." if refused is None
                        else f"Ignored saved {label.lower()} hand ({refused}).")
    return messages


def save_hand_profile(builder: "PacketBuilder", path: Path) -> None:
    """Save each measured hand, keeping saved hands not measured this run."""
    hands = {}
    try:
        hands = dict(json.loads(path.read_text(encoding="utf-8")).get("hands", {}))
    except (OSError, json.JSONDecodeError, AttributeError, TypeError):
        pass
    for label, fitter in builder.fitters.items():
        profile = fitter.profile()
        if profile is not None:
            hands[label] = profile
    if not hands:
        return
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(json.dumps({"version": 1, "hands": hands}, indent=1), encoding="utf-8")
    os.replace(tmp, path)


def _replay_lines(path: Path, loop: bool):
    """Recorded frames, paced to their timestamps."""
    while True:
        start = None
        with path.open(encoding="utf-8") as f:
            for line in f:
                try:
                    ts = float(json.loads(line)["timestamp_ms"])
                except (json.JSONDecodeError, KeyError, ValueError):
                    continue
                if start is None:
                    start = (time.monotonic() * 1000.0 - ts)
                wait = (start + ts) - time.monotonic() * 1000.0
                if wait > 0:
                    time.sleep(wait / 1000.0)
                yield line
        if not loop:
            return


def main(argv=None) -> int:
    args, tracking_args = parse_args(argv)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    builder = PacketBuilder(args.view, args.fit)
    if args.palm_refine is not None:
        for fitter in builder.fitters.values():
            fitter.refine_deg = max(0.0, args.palm_refine)
    profile_path = None
    if not args.no_hand_profile and (args.hand_profile or not args.replay):
        profile_path = args.hand_profile or HAND_PROFILE
        for message in load_hand_profile(builder, profile_path):
            print(message, file=sys.stderr)

    def profile_version():
        return sum(f.profile_version for f in builder.fitters.values())

    saved_version, saved_at = profile_version(), time.monotonic()

    def save_profile():
        nonlocal saved_version, saved_at
        saved_version, saved_at = profile_version(), time.monotonic()
        try:
            save_hand_profile(builder, profile_path)
        except OSError as error:
            print(f"Could not save your hand to {profile_path} ({error}).", file=sys.stderr)

    process = None
    if args.replay:
        lines = _replay_lines(args.replay, args.loop)
    else:
        process = subprocess.Popen(
            [sys.executable, str(HAND_TRACKING), "--camera", args.camera,
             "--control-port", str(control_port(args.port)), *tracking_args],
            stdout=subprocess.PIPE, text=True, bufsize=1,
        )
        lines = process.stdout
    record_file = args.record.open("x", encoding="utf-8") if args.record else None
    try:
        for line in lines:
            if record_file:
                record_file.write(line)
            try:
                packets = builder.process(json.loads(line))
            except (json.JSONDecodeError, KeyError, IndexError, TypeError, ValueError):
                continue
            for message in builder.messages:
                print(message, file=sys.stderr)
            builder.messages.clear()
            if (profile_path and profile_version() != saved_version
                    and time.monotonic() - saved_at >= PROFILE_SAVE_S):
                save_profile()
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
        if profile_path and profile_version() != saved_version:
            save_profile()
        if record_file:
            record_file.close()
        if process:
            process.terminate()
            process.wait()
        sock.close()
    return (process.returncode or 0) if process else 0


if __name__ == "__main__":
    raise SystemExit(main())
