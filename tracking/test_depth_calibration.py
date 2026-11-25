"""Geometry and calibration lifecycle tests; no camera or model required."""

from copy import deepcopy
import math
import unittest

from depth_calibration import RelativeDepthCalibration


def make_hand(label="Right", scale=1.0, center=(320, 240), angle=0.0, score=0.99):
    """A fixed palm transformed in the image, independent of detector output."""
    palm = {0: (0, 70), 5: (-60, -10), 9: (-20, -30),
            13: (20, -30), 17: (60, -10)}
    cosine, sine = math.cos(angle), math.sin(angle)
    landmarks = []
    for index in range(21):
        x, y = palm.get(index, (index - 10, -40))
        x, y = (center[0] + scale * (x * cosine - y * sine),
                center[1] + scale * (x * sine + y * cosine))
        landmarks.append({
            "index": index,
            "name": "wrist" if index == 0 else f"joint_{index}",
            "pixel": {"x": x, "y": y},
            "normalized": {"x": x / 640, "y": y / 480, "z": -index * 0.01},
            "world_meters": {"x": index * 0.001, "y": 0.0, "z": -index * 0.001},
        })
    return {"handedness": label, "handedness_score": score, "landmarks": landmarks}


def make_record(*hands, timestamp=0, width=640, height=480, mirrored=False):
    return {"timestamp_ms": timestamp, "image_width": width, "image_height": height,
            "mirrored": mirrored, "hands": list(hands)}


class RelativeDepthCalibrationTests(unittest.TestCase):
    def setUp(self):
        self.calibration = RelativeDepthCalibration(delay_ms=0, sample_count=1)

    def calibrate(self, *hands, timestamp=0):
        self.calibration.request(timestamp)
        record = make_record(*(hands or (make_hand(),)), timestamp=timestamp)
        self.calibration.update(record)
        self.assertEqual(record["depth_calibration"]["state"], "calibrated")
        return record

    def assert_unavailable_ratios(self, depth, status="unavailable"):
        self.assertEqual(depth["status"], status)
        self.assertIsNone(depth["depth_ratio"])
        self.assertIsNone(depth["depth_change_ratio"])

    def test_uncalibrated_output_has_no_invented_depth(self):
        record = make_record(make_hand())
        self.calibration.update(record)
        self.assertEqual(record["depth_calibration"]["state"], "uncalibrated")
        self.assert_unavailable_ratios(record["hands"][0]["calibrated_depth"], "uncalibrated")

    def test_baseline_is_zero_and_scale_changes_have_correct_sign(self):
        baseline = self.calibrate(timestamp=123)
        depth = baseline["hands"][0]["calibrated_depth"]
        self.assertEqual(depth["status"], "calibrated")
        self.assertAlmostEqual(depth["depth_ratio"], 1.0)
        self.assertAlmostEqual(depth["depth_change_ratio"], 0.0)
        self.assertEqual(depth["baseline_timestamp_ms"], 123)

        for scale, expected_ratio in ((2.0, 0.5), (0.5, 2.0)):
            with self.subTest(scale=scale):
                record = make_record(make_hand(scale=scale), timestamp=124)
                self.calibration.update(record)
                depth = record["hands"][0]["calibrated_depth"]
                self.assertAlmostEqual(depth["depth_ratio"], expected_ratio)
                self.assertAlmostEqual(depth["depth_change_ratio"], expected_ratio - 1.0)
                self.assertEqual(depth["baseline_timestamp_ms"], 123)

    def test_image_translation_and_in_plane_rotation_do_not_change_depth(self):
        self.calibrate()
        for center, angle in (((420, 300), 0.0), ((320, 240), math.pi / 2),
                              ((220, 190), math.pi / 3)):
            with self.subTest(center=center, angle=angle):
                record = make_record(make_hand(center=center, angle=angle), timestamp=1)
                self.calibration.update(record)
                depth = record["hands"][0]["calibrated_depth"]
                self.assertEqual(depth["status"], "calibrated")
                self.assertAlmostEqual(depth["depth_change_ratio"], 0.0)

    def test_finger_articulation_does_not_change_palm_depth(self):
        self.calibrate()
        hand = make_hand()
        for index in (4, 8, 12, 16, 20):
            hand["landmarks"][index]["pixel"] = {"x": 300.0, "y": 350.0}
        record = make_record(hand, timestamp=1)
        self.calibration.update(record)
        self.assertAlmostEqual(hand["calibrated_depth"]["depth_change_ratio"], 0.0)

    def test_hands_have_independent_baselines_when_detection_order_changes(self):
        left = make_hand("Left", scale=0.8, center=(180, 240))
        right = make_hand("Right", scale=1.2, center=(440, 240))
        baseline = self.calibrate(left, right)
        self.assertEqual(set(baseline["depth_calibration"]["calibrated_hands"]), {"Left", "Right"})
        record = make_record(
            make_hand("Right", scale=0.6, center=(440, 240)),
            make_hand("Left", scale=1.6, center=(180, 240)), timestamp=1,
        )
        self.calibration.update(record)
        self.assertAlmostEqual(record["hands"][0]["calibrated_depth"]["depth_ratio"], 2.0)
        self.assertAlmostEqual(record["hands"][1]["calibrated_depth"]["depth_ratio"], 0.5)

    def test_calibrating_second_hand_preserves_first_hand_baseline(self):
        self.calibrate(make_hand("Left"), timestamp=1)
        self.calibrate(make_hand("Right", scale=1.5), timestamp=2)
        record = make_record(make_hand("Left"), make_hand("Right", scale=1.5), timestamp=3)
        self.calibration.update(record)
        for hand in record["hands"]:
            self.assertEqual(hand["calibrated_depth"]["status"], "calibrated")
            self.assertAlmostEqual(hand["calibrated_depth"]["depth_change_ratio"], 0.0)
        self.assertEqual(record["hands"][0]["calibrated_depth"]["baseline_timestamp_ms"], 1)

    def test_reset_clears_baseline_and_pending_capture(self):
        self.calibrate()
        self.calibration.request(10)
        self.calibration.reset()
        record = make_record(make_hand(), timestamp=11)
        self.calibration.update(record)
        self.assertEqual(record["depth_calibration"]["state"], "uncalibrated")
        self.assertEqual(record["depth_calibration"]["calibrated_hands"], [])
        self.assert_unavailable_ratios(record["hands"][0]["calibrated_depth"], "uncalibrated")

    def test_invalid_geometry_or_confidence_does_not_emit_depth(self):
        self.calibrate()
        invalids = {
            "low confidence": make_hand(score=0.69),
            "tiny palm": make_hand(scale=0.01),
            "outside frame": make_hand(center=(-100, 240)),
            "nan": make_hand(),
            "infinity": make_hand(),
        }
        invalids["nan"]["landmarks"][5]["pixel"]["x"] = float("nan")
        invalids["infinity"]["landmarks"][9]["pixel"]["y"] = float("inf")
        for name, hand in invalids.items():
            with self.subTest(case=name):
                record = make_record(hand, timestamp=1)
                self.calibration.update(record)
                self.assert_unavailable_ratios(hand["calibrated_depth"])
                self.assertTrue(hand["calibrated_depth"]["reason"])

    def test_duplicate_handedness_is_ambiguous(self):
        self.calibrate()
        record = make_record(make_hand(center=(180, 240)), make_hand(center=(440, 240)), timestamp=1)
        self.calibration.update(record)
        for hand in record["hands"]:
            self.assert_unavailable_ratios(hand["calibrated_depth"])
            self.assertTrue(hand["calibrated_depth"]["reason"])

    def test_frame_configuration_changes_invalidate_baselines(self):
        for kwargs in ({"width": 1280}, {"height": 720}, {"mirrored": True}):
            with self.subTest(configuration=kwargs):
                self.setUp()
                self.calibrate()
                record = make_record(make_hand(), timestamp=1, **kwargs)
                self.calibration.update(record)
                self.assertEqual(record["depth_calibration"]["calibrated_hands"], [])
                self.assert_unavailable_ratios(record["hands"][0]["calibrated_depth"], "uncalibrated")

    def test_countdown_waits_before_collecting_baseline(self):
        self.calibration = RelativeDepthCalibration(delay_ms=1000, sample_count=2)
        self.calibration.request(100)
        record = make_record(make_hand(), timestamp=1099)
        self.calibration.update(record)
        self.assertEqual(record["depth_calibration"]["state"], "countdown")
        record = make_record(make_hand(), timestamp=1100)
        self.calibration.update(record)
        self.assertEqual(record["depth_calibration"]["state"], "collecting")
        record = make_record(make_hand(), timestamp=1133)
        self.calibration.update(record)
        self.assertEqual(record["depth_calibration"]["state"], "calibrated")

    def test_missing_or_invalid_frames_break_consecutive_sampling(self):
        for interrupted_hands in ((), (make_hand(score=0.1),)):
            with self.subTest(interrupted_hands=len(interrupted_hands)):
                self.calibration = RelativeDepthCalibration(delay_ms=0, sample_count=3)
                self.calibration.request(0)
                for timestamp in (0, 1):
                    self.calibration.update(make_record(make_hand(), timestamp=timestamp))
                self.calibration.update(make_record(*deepcopy(interrupted_hands), timestamp=2))
                for timestamp in (3, 4):
                    record = make_record(make_hand(), timestamp=timestamp)
                    self.calibration.update(record)
                    self.assertEqual(record["depth_calibration"]["state"], "collecting")
                record = make_record(make_hand(), timestamp=5)
                self.calibration.update(record)
                self.assertEqual(record["depth_calibration"]["state"], "calibrated")

    def test_large_scale_jump_restarts_stable_sampling(self):
        self.calibration = RelativeDepthCalibration(delay_ms=0, sample_count=3)
        self.calibration.request(0)
        for timestamp in (0, 1):
            self.calibration.update(make_record(make_hand(), timestamp=timestamp))
        jumped = make_record(make_hand(scale=2.0), timestamp=2)
        self.calibration.update(jumped)
        self.assertEqual(jumped["depth_calibration"]["state"], "collecting")
        # Allow the jump frame to either begin the new sample window or be
        # discarded. Three further stable frames must finish calibration.
        for timestamp in (3, 4, 5):
            record = make_record(make_hand(scale=2.0), timestamp=timestamp)
            self.calibration.update(record)
        self.assertEqual(record["depth_calibration"]["state"], "calibrated")
        self.assertAlmostEqual(record["hands"][0]["calibrated_depth"]["depth_change_ratio"], 0.0)

    def test_raw_landmark_coordinates_are_preserved(self):
        record = make_record(make_hand())
        raw_hand = deepcopy(record["hands"][0])
        self.calibration.request(0)
        self.calibration.update(record)
        calibrated_hand = deepcopy(record["hands"][0])
        calibrated_hand.pop("calibrated_depth")
        self.assertEqual(calibrated_hand, raw_hand)
        self.assertEqual(calibrated_hand["landmarks"][0]["normalized"]["z"], 0.0)


if __name__ == "__main__":
    unittest.main()
