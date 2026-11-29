"""Preview layout regressions without a camera or desktop window."""

from copy import deepcopy
import unittest
from unittest.mock import patch

import cv2
import numpy as np

from hand_tracking import (
    CAMERA_VIEW_HEIGHT, CAMERA_VIEW_WIDTH, HEADER_HEIGHT, NEXT_HAND_BUTTON,
    PREVIEW_HEIGHT, PREVIEW_WIDTH, create_preview, preview_action_at,
)
from test_depth_calibration import make_hand, make_record


def preview_record(*hands, width=640, height=480):
    record = make_record(*hands, width=width, height=height)
    record["timing"] = {"inference_ms": 10.0, "processing_ms": 15.0}
    return record


def camera_area(preview):
    return preview[HEADER_HEIGHT:HEADER_HEIGHT + CAMERA_VIEW_HEIGHT, :CAMERA_VIEW_WIDTH]


class PreviewLayoutTests(unittest.TestCase):
    def render(self, frame, record, selected_hand=0):
        return create_preview(frame.copy(), record, "normalized", 33.3, [33.3],
                              selected_hand=selected_hand)

    def test_hand_count_never_changes_canvas_or_camera_scale(self):
        frame = np.full((480, 640, 3), 110, dtype=np.uint8)
        reference = self.render(frame, preview_record())
        # Isolate the image layout from the deliberately different skeletons.
        with patch("hand_tracking.draw_landmarks"):
            for count in (0, 1, 2, 4):
                with self.subTest(hand_count=count):
                    hands = [make_hand("Left" if i % 2 else "Right") for i in range(count)]
                    preview = self.render(frame, preview_record(*hands))
                    self.assertEqual(preview.shape, (PREVIEW_HEIGHT, PREVIEW_WIDTH, 3))
                    np.testing.assert_array_equal(camera_area(preview), camera_area(reference))

    def test_portrait_and_landscape_inputs_are_letterboxed_without_stretching(self):
        for width, height in ((640, 480), (1280, 720), (400, 800), (1700, 300)):
            with self.subTest(source=(width, height)):
                frame = np.zeros((height, width, 3), dtype=np.uint8)
                colors = ((30, 80, 170), (170, 80, 30), (80, 170, 30), (170, 30, 80))
                frame[:height // 2, :width // 2] = colors[0]
                frame[:height // 2, width // 2:] = colors[1]
                frame[height // 2:, :width // 2] = colors[2]
                frame[height // 2:, width // 2:] = colors[3]
                preview = self.render(frame, preview_record(width=width, height=height))
                area = camera_area(preview)
                ys, xs = np.nonzero(np.any(area != 25, axis=2))
                left, right, top, bottom = xs.min(), xs.max(), ys.min(), ys.max()
                displayed_width, displayed_height = right - left + 1, bottom - top + 1
                scale = min(CAMERA_VIEW_WIDTH / width, CAMERA_VIEW_HEIGHT / height)
                self.assertEqual((displayed_width, displayed_height),
                                 (round(width * scale), round(height * scale)))
                self.assertLessEqual(abs(left - (CAMERA_VIEW_WIDTH - right - 1)), 1)
                self.assertLessEqual(abs(top - (CAMERA_VIEW_HEIGHT - bottom - 1)), 1)
                # All four source corners remain present in the displayed image.
                for pixel, color in zip((area[top, left], area[top, right],
                                         area[bottom, left], area[bottom, right]), colors):
                    np.testing.assert_array_equal(pixel, color)

    def test_switching_table_preserves_both_hands_in_camera_and_record(self):
        left = make_hand("Left", center=(180, 240))
        right = make_hand("Right", center=(440, 240))
        left["calibrated_depth"] = {"depth_change_ratio": -0.2}
        right["calibrated_depth"] = {"depth_change_ratio": 0.25}
        record = preview_record(right, left)
        original = deepcopy(record)
        frame = np.full((480, 640, 3), 110, dtype=np.uint8)
        previews = []
        for selected, expected in ((0, "Left"), (1, "Right"), (2, "Left")):
            with self.subTest(selected=selected), patch("hand_tracking.cv2.putText", wraps=cv2.putText) as labels:
                preview = self.render(frame, record, selected)
                previews.append(preview)
                sidebar_labels = [call.args[1] for call in labels.call_args_list
                                  if call.args[2][0] >= CAMERA_VIEW_WIDTH]
                titles = [label for label in sidebar_labels if "hand  |  label confidence" in label]
                self.assertEqual(len(titles), 1)
                self.assertTrue(titles[0].startswith(expected + " hand"))
                camera_labels = [call.args[1] for call in labels.call_args_list
                                 if call.args[2][0] < CAMERA_VIEW_WIDTH]
                self.assertIn("Left | Z -20.0% (est)", camera_labels)
                self.assertIn("Right | Z +25.0% (est)", camera_labels)
        np.testing.assert_array_equal(camera_area(previews[0]), camera_area(previews[1]))
        self.assertFalse(np.array_equal(previews[0][:, CAMERA_VIEW_WIDTH:],
                                        previews[1][:, CAMERA_VIEW_WIDTH:]))
        np.testing.assert_array_equal(previews[0], previews[2])
        self.assertEqual(record, original)

    def test_hand_order_is_stable_when_detector_reorders_results(self):
        frame = np.zeros((480, 640, 3), dtype=np.uint8)
        left, right = make_hand("Left"), make_hand("Right")
        for selected in (0, 1):
            first = self.render(frame, preview_record(left, right), selected)
            reordered = self.render(frame, preview_record(right, left), selected)
            np.testing.assert_array_equal(first[:, CAMERA_VIEW_WIDTH:],
                                          reordered[:, CAMERA_VIEW_WIDTH:])

    def test_next_hand_button_hit_bounds(self):
        left, top, right, bottom = NEXT_HAND_BUTTON
        for x, y in ((left, top), (right, bottom), ((left + right) // 2, (top + bottom) // 2)):
            self.assertEqual(preview_action_at(x, y), "next_hand")
        for x, y in ((left - 1, top), (right + 1, bottom), (left, top - 1), (right, bottom + 1)):
            self.assertIsNone(preview_action_at(x, y))


if __name__ == "__main__":
    unittest.main()
