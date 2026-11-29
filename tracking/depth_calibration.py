"""Approximate camera-axis wrist motion from changes in apparent palm size.

The output is a fraction of baseline camera distance, not meters. It assumes
the same palm pose, camera position and zoom. Raw MediaPipe landmarks are never
modified: their wrist-relative Z cannot measure whole-hand translation.
"""
from __future__ import annotations
from collections import Counter, deque
from itertools import combinations
import math
from statistics import median

#wrist, index finder base, middle finger base, ring finger base, pinky finger base
PALM_INDICES = (0, 5, 9, 13, 17)

#calculate apparent size of the palm in pixels
def palm_scale(hand: dict, width: int, height: int) -> tuple[float | None, str | None]:
    #make sure MP is confident in left/right classificaiton
    score = hand["handedness_score"]
    if not math.isfinite(score) or score < 0.7:
        return None, "Hand label uncertain"
    if hand["handedness"] not in ("Left", "Right"):
        return None, "Unknown hand label"

    #Get all 5 palm landmarks in pixel coordinates
    points = [hand["landmarks"][index]["pixel"] for index in PALM_INDICES]
    #Make sure palm coordinates are valid and within the camera frame
    for point in points:
        x, y = point["x"], point["y"]
        if not math.isfinite(x) or not math.isfinite(y):
            return None, "Invalid palm coordinates"
        if not (0 <= x < width and 0 <= y < height):
            return None, "Keep the whole palm in view"
        
    #calculate squared distances between every unique pair of palm landmarks
    squared_distances = [
        (a["x"] - b["x"]) ** 2 + (a["y"] - b["y"]) ** 2
        for a, b in combinations(points, 2)
    ]

    #combine the 10 distances into one palm size measurement using RMS
    scale = math.sqrt(sum(squared_distances) / len(squared_distances))

    #Reject palms that are too small to measure reliably
    if scale < 20:
        return None, "Move closer; palm is too small"
    return scale, None
 

#Establish baseline palm size and use it to estimate relative hand depth
class RelativeDepthCalibration:
    def __init__(self, delay_ms: int = 3000, sample_count: int = 15):
        #validate the calibration settings
        if delay_ms < 0 or sample_count < 1:
            raise ValueError("Calibration needs a nonnegative delay and at least one sample")
        #set countdown duration and required number of measurements
        self.delay_ms = delay_ms
        self.sample_count = sample_count
        #store camera resolution and mirror settings once tracking begins
        self._frame_geometry = None
        self.reset()

    def reset(self) -> None:
        self._baselines = {}
        self._capture_at = None
        self._samples = {}

    def request(self, timestamp_ms: int) -> None:
        self._capture_at = timestamp_ms + self.delay_ms
        self._samples = {}

    def update(self, record: dict) -> None:
        geometry = (record["image_width"], record["image_height"], record["mirrored"])
        geometry_changed = self._frame_geometry is not None and geometry != self._frame_geometry
        if geometry_changed:
            self.reset()
        self._frame_geometry = geometry
        width, height, _ = geometry
        timestamp = record["timestamp_ms"]
        counts = Counter(hand["handedness"] for hand in record["hands"])
        measurements = []
        for hand in record["hands"]:
            if counts[hand["handedness"]] != 1:
                measurements.append((None, "Duplicate hand labels; show one hand of each side"))
            else:
                measurements.append(palm_scale(hand, width, height))

        state = "calibrated" if self._baselines else "uncalibrated"
        message = ("Baseline set. Recalibrate if the camera or palm angle changes."
                   if self._baselines else "Click Calibrate or press K to set your resting hand position.")
        if geometry_changed:
            message = "Image size or mirror changed. Please recalibrate."
        if self._capture_at is not None:
            if timestamp < self._capture_at:
                state = "countdown"
                seconds = math.ceil((self._capture_at - timestamp) / 1000)
                message = f"Calibrating in {seconds}s. Place your hand flat and hold still."
            else:
                state = "collecting"
                message = "Show your whole palm and hold still to capture the baseline."
                if not measurements or any(scale is None for scale, _ in measurements):
                    self._samples = {}
                    reason = next((reason for _, reason in measurements if reason), None)
                    if reason:
                        message = reason + ". Hold still to calibrate."
                else:
                    labels = set(counts)
                    if labels != set(self._samples):
                        self._samples = {label: deque(maxlen=self.sample_count) for label in labels}
                    for hand, (scale, _) in zip(record["hands"], measurements):
                        self._samples[hand["handedness"]].append(scale)
                    collected = min(len(samples) for samples in self._samples.values())
                    stable = all(
                        (max(samples) - min(samples)) / median(samples) <= 0.08
                        for samples in self._samples.values()
                    )
                    message = f"Hold still: capturing baseline {collected}/{self.sample_count}."
                    if not stable:
                        message = "Palm size is changing. Hold still to capture the baseline."
                    elif collected == self.sample_count:
                        for label, samples in self._samples.items():
                            self._baselines[label] = (median(samples), timestamp)
                        self._capture_at = None
                        self._samples = {}
                        state = "calibrated"
                        message = "Baseline set. Move toward or away; keep the same palm angle."

        for hand, (scale, reason) in zip(record["hands"], measurements):
            baseline = self._baselines.get(hand["handedness"])
            depth = {
                "status": "uncalibrated",
                "depth_ratio": None,
                "depth_change_ratio": None,
                "baseline_timestamp_ms": baseline[1] if baseline else None,
                "reason": "Calibrate this hand first",
            }
            if scale is None:
                depth.update(status="unavailable", reason=reason)
            elif baseline is not None:
                ratio = baseline[0] / scale
                depth.update(status="calibrated", depth_ratio=ratio,
                             depth_change_ratio=ratio - 1, reason=None)
            hand["calibrated_depth"] = depth
        record["depth_calibration"] = {
            "state": state,
            "message": message,
            "calibrated_hands": sorted(self._baselines),
        }
