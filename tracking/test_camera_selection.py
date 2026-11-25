"""Camera choice tests that never activate a physical camera."""

from contextlib import redirect_stderr
from io import StringIO
import unittest
from unittest.mock import patch

import cv2

from camera_selection import CameraInfo, list_cameras, resolve_camera


class CameraSelectionTests(unittest.TestCase):
    def setUp(self):
        self.builtin = CameraInfo(0, "FaceTime HD Camera", cv2.CAP_AVFOUNDATION)
        self.iphone = CameraInfo(2, "David's iPhone Camera", cv2.CAP_AVFOUNDATION, True)
        self.desk = CameraInfo(1, "David's iPhone Desk View", cv2.CAP_AVFOUNDATION, False, True)

    def test_numeric_camera_does_not_require_discovery(self):
        with patch("camera_selection.list_cameras", side_effect=AssertionError("unexpected discovery")):
            self.assertEqual(resolve_camera("2").index, 2)
            self.assertEqual(resolve_camera(0).backend, cv2.CAP_ANY)
            with self.assertRaises(ValueError):
                resolve_camera("-1")

    def test_explicit_iphone_ignores_desk_view(self):
        with patch("camera_selection.list_cameras", return_value=[self.builtin, self.desk, self.iphone]):
            self.assertEqual(resolve_camera("iphone"), self.iphone)

    def test_no_iphone_fails_instead_of_selecting_builtin(self):
        with patch("camera_selection.list_cameras", return_value=[self.builtin, self.desk]):
            with self.assertRaisesRegex(RuntimeError, "No iPhone"):
                resolve_camera("iphone")

    def test_multiple_iphones_require_explicit_choice(self):
        second = CameraInfo(3, "Another iPhone", cv2.CAP_AVFOUNDATION, True)
        with patch("camera_selection.list_cameras", return_value=[self.iphone, second]), \
                patch("camera_selection.sys.platform", "darwin"):
            for selection in ("iphone", "auto"):
                with self.subTest(selection=selection), self.assertRaisesRegex(RuntimeError, "More than one"):
                    resolve_camera(selection)

    def test_exact_name_wins_over_substring_and_ambiguity_is_rejected(self):
        short = CameraInfo(0, "Camera", cv2.CAP_AVFOUNDATION)
        with patch("camera_selection.list_cameras", return_value=[short, self.iphone]):
            self.assertEqual(resolve_camera("camera"), short)
            self.assertEqual(resolve_camera("DAVID"), self.iphone)
        with patch("camera_selection.list_cameras", return_value=[self.builtin, self.iphone]):
            with self.assertRaisesRegex(RuntimeError, "More than one"):
                resolve_camera("camera")

    def test_auto_prefers_iphone_then_ordinary_camera(self):
        with patch("camera_selection.sys.platform", "darwin"):
            for devices, expected in (([self.builtin, self.desk, self.iphone], self.iphone),
                                      ([self.desk, self.builtin], self.builtin)):
                with self.subTest(devices=devices), patch("camera_selection.list_cameras", return_value=devices):
                    self.assertEqual(resolve_camera("auto"), expected)

    def test_auto_does_not_select_desk_view_implicitly(self):
        with patch("camera_selection.sys.platform", "darwin"), \
                patch("camera_selection.list_cameras", return_value=[self.desk]):
            with self.assertRaisesRegex(RuntimeError, "Only Desk View"):
                resolve_camera("auto")

    def test_auto_fallback_is_reported_but_explicit_request_fails(self):
        with patch("camera_selection.sys.platform", "darwin"), \
                patch("camera_selection.list_cameras", side_effect=RuntimeError("unavailable")), \
                redirect_stderr(StringIO()) as output:
            self.assertEqual(resolve_camera("auto").index, 0)
            self.assertIn("discovery unavailable", output.getvalue())
            with self.assertRaises(RuntimeError):
                resolve_camera("iphone")

    def test_non_macos_auto_preserves_default_and_names_explain_limitation(self):
        with patch("camera_selection.sys.platform", "linux"):
            self.assertEqual(resolve_camera("auto").index, 0)
            with self.assertRaisesRegex(RuntimeError, "macOS"):
                resolve_camera("iphone")

    def test_discovery_preserves_backend_index_order_and_classifies_devices(self):
        rows = [("Phone desk", "AVCaptureDeviceTypeDeskViewCamera"),
                ("Renamed phone", "AVCaptureDeviceTypeContinuityCamera"),
                ("FaceTime HD Camera", "AVCaptureDeviceTypeBuiltInWideAngleCamera")]
        with patch("camera_selection.sys.platform", "darwin"), \
                patch("camera_selection._mac_camera_rows", return_value=rows):
            cameras = list_cameras()
        self.assertEqual([item.index for item in cameras], [0, 1, 2])
        self.assertTrue(cameras[0].is_desk_view)
        self.assertFalse(cameras[0].is_iphone)
        self.assertTrue(cameras[1].is_iphone)
        self.assertTrue(all(item.backend == cv2.CAP_AVFOUNDATION for item in cameras))


if __name__ == "__main__":
    unittest.main()
