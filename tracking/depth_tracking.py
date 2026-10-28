"""Estimate relative hand depth using multiple palm landmarks."""

import math
from collections import deque
from statistics import median


def distance(a, b):
    """Measure the 2D distance between two landmarks."""
    return math.hypot(
        a["x"] - b["x"],
        a["y"] - b["y"]
    )


def estimate_depth(landmarks):
    """Estimate apparent hand size using several palm measurements."""

    # Palm landmarks are less affected by folded fingers.
    pairs = [
        (5, 17),  # Palm width
        (0, 9),   # Wrist to middle knuckle
        (0, 5),   # Wrist to index knuckle
        (0, 17),  # Wrist to pinky knuckle
    ]

    measurements = []

    for start, end in pairs:
        size = distance(landmarks[start], landmarks[end])

        if size > 0.001:
            measurements.append(size)

    if not measurements:
        return 0.0

    # Median reduces the influence of unusually large measurements.
    return median(measurements)


class DepthTracker:
    def __init__(self):
        self.history = deque(maxlen=5)
        self.smoothed_depth = None
        self.reference_depth = None
        self.previous_depth = None

    def update(self, current_depth):
        """Update smoothed depth and movement direction."""

        if current_depth <= 0:
            return "STABLE"

        self.history.append(current_depth)

        # Reduce sudden measurement spikes.
        filtered_depth = median(self.history)

        if self.smoothed_depth is None:
            self.smoothed_depth = filtered_depth
            self.reference_depth = filtered_depth
            self.previous_depth = filtered_depth
            return "STABLE"

        # Smooth depth over time.
        self.smoothed_depth = (
            0.3 * filtered_depth
            + 0.7 * self.smoothed_depth
        )

        difference = (
            self.smoothed_depth - self.previous_depth
        )

        threshold = 0.002

        if difference > threshold:
            movement = "CLOSER"
        elif difference < -threshold:
            movement = "FARTHER"
        else:
            movement = "STABLE"

        self.previous_depth = self.smoothed_depth

        return movement

    def get_relative_depth(self):
        """Return depth relative to the starting hand position."""

        if self.reference_depth is None:
            return 1.0

        return self.smoothed_depth / self.reference_depth
