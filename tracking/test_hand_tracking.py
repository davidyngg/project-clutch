"""Run with: tracking/.venv/bin/python -m unittest discover -s tracking -v"""

import json
from types import SimpleNamespace as Record
import unittest

import numpy as np

from hand_tracking import DEFAULT_MODEL, extract_coordinates, mp, python, vision


class CoordinateTests(unittest.TestCase):
    def test_preserves_hand_labels_units_and_landmark_order(self):
        result = Record(
            hand_landmarks=[[Record(x=0.25, y=0.75, z=-0.1) for _ in range(21)]] * 2,
            hand_world_landmarks=[[Record(x=0.01, y=-0.02, z=0.03) for _ in range(21)]] * 2,
            handedness=[[Record(category_name=label, score=0.95)] for label in ("Left", "Right")],
        )
        record = json.loads(json.dumps(extract_coordinates(result, 640, 480, 42, True)))
        self.assertEqual(record["timestamp_ms"], 42)
        self.assertTrue(record["mirrored"])
        self.assertEqual([hand["handedness"] for hand in record["hands"]], ["Left", "Right"])
        for hand in record["hands"]:
            self.assertEqual(len(hand["landmarks"]), 21)
            point = hand["landmarks"][8]
            self.assertEqual(point["name"], "index_finger_tip")
            self.assertEqual(point["pixel"], {"x": 160.0, "y": 360.0})
            self.assertEqual(point["normalized"]["z"], -0.1)
            self.assertEqual(point["world_meters"], {"x": 0.01, "y": -0.02, "z": 0.03})

    def test_empty_frame_clears_hands(self):
        result = Record(hand_landmarks=[], hand_world_landmarks=[], handedness=[])
        self.assertEqual(extract_coordinates(result, 640, 480, 0)["hands"], [])

    @unittest.skipUnless(DEFAULT_MODEL.is_file(), "download the model to test inference")
    def test_real_model_accepts_sequential_video_frames(self):
        options = vision.HandLandmarkerOptions(
            base_options=python.BaseOptions(model_asset_path=str(DEFAULT_MODEL)),
            running_mode=vision.RunningMode.VIDEO,
            num_hands=2,
        )
        image = mp.Image(image_format=mp.ImageFormat.SRGB,
                         data=np.zeros((240, 320, 3), dtype=np.uint8))
        with vision.HandLandmarker.create_from_options(options) as detector:
            for timestamp in (0, 33, 66):
                result = detector.detect_for_video(image, timestamp)
                self.assertEqual(extract_coordinates(result, 320, 240, timestamp)["hands"], [])


if __name__ == "__main__":
    unittest.main()
