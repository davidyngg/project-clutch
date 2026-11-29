"""Run from the project root with:
addons/hand_tracking/runtime/mediapipe-venv/bin/python -m unittest discover -s addons/hand_tracking/python -v"""

import json
from contextlib import ExitStack, redirect_stderr, redirect_stdout
from io import StringIO
from types import SimpleNamespace as Record
import unittest
from unittest.mock import Mock, patch

import numpy as np

from depth_calibration import RelativeDepthCalibration
from hand_tracking import (DEFAULT_MODEL, extract_coordinates, mp, parse_args,
                           python, run, vision)
from test_depth_calibration import make_hand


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


class CalibrationControlTests(unittest.TestCase):
    def test_keyboard_and_mouse_controls_reach_exported_frames(self):
        hand = make_hand()
        result = Record(
            hand_landmarks=[[Record(**point["normalized"]) for point in hand["landmarks"]]],
            hand_world_landmarks=[[Record(**point["world_meters"]) for point in hand["landmarks"]]],
            handedness=[[Record(category_name="Right", score=0.99)]],
        )
        for controls in ("keyboard", "mouse"):
            with self.subTest(controls=controls), ExitStack() as stack:
                output = stack.enter_context(redirect_stdout(StringIO()))
                factory = stack.enter_context(patch("hand_tracking.vision.HandLandmarker.create_from_options"))
                factory.return_value.__enter__.return_value.detect_for_video.return_value = result
                camera = Mock()
                camera.read.return_value = (True, np.zeros((480, 640, 3), dtype=np.uint8))
                camera.isOpened.return_value = True
                stack.enter_context(patch("hand_tracking.cv2.VideoCapture", return_value=camera))
                stack.enter_context(patch("hand_tracking.RelativeDepthCalibration",
                                          return_value=RelativeDepthCalibration(delay_ms=0, sample_count=1)))
                for name in ("namedWindow", "resizeWindow", "imshow", "destroyAllWindows"):
                    stack.enter_context(patch(f"hand_tracking.cv2.{name}"))
                stack.enter_context(patch("hand_tracking.cv2.getWindowProperty", return_value=1))
                mouse = stack.enter_context(patch("hand_tracking.cv2.setMouseCallback"))
                keys = iter((ord("k"), -1, ord("r"), ord("q")))

                def next_key(delay):
                    key = next(keys)
                    if controls == "mouse" and key in (ord("k"), ord("r")):
                        callback = mouse.call_args.args[1]
                        x = 100 if key == ord("k") else 270
                        callback(4, x, 105, 0, None)  # OpenCV EVENT_LBUTTONUP
                        return -1
                    return key

                stack.enter_context(patch("hand_tracking.cv2.waitKey", side_effect=next_key))
                run(parse_args(["--camera", "0", "--max-frames", "4"]))
                records = [json.loads(line) for line in output.getvalue().splitlines()]
                self.assertEqual([item["depth_calibration"]["state"] for item in records],
                                 ["uncalibrated", "calibrated", "calibrated", "uncalibrated"])
                self.assertEqual(records[1]["hands"][0]["calibrated_depth"]["depth_change_ratio"], 0)
                self.assertIsNone(records[3]["hands"][0]["calibrated_depth"]["depth_change_ratio"])
                camera.release.assert_called_once()

    def test_auto_calibration_requires_video_but_supports_headless(self):
        args = parse_args(["--calibrate", "--no-preview"])
        self.assertTrue(args.calibrate)
        with redirect_stderr(StringIO()), self.assertRaises(SystemExit) as error:
            parse_args(["--calibrate", "--image", "hand.png"])
        self.assertEqual(error.exception.code, 2)


if __name__ == "__main__":
    unittest.main()
