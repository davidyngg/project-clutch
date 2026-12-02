"""Select named macOS cameras using the same device ordering as OpenCV.

OpenCV's AVFoundation capture backend sorts video + muxed devices by uniqueID.
Enumerating with another backend (for example ffmpeg) can produce different
indices. This read-only lookup runs in the capture process and needs no extra
Python packages. It does not open a camera or change iPhone lens/zoom settings.
"""
from __future__ import annotations
from dataclasses import dataclass
from functools import cmp_to_key
import ctypes
import sys

import cv2


@dataclass(frozen=True)
class CameraInfo:
    index: int
    name: str
    backend: int
    is_iphone: bool = False
    is_desk_view: bool = False


def _mac_camera_rows() -> list[tuple[str, str]]:
    """Return (name, device type) pairs in OpenCV AVFoundation index order."""
    ctypes.CDLL("/System/Library/Frameworks/Foundation.framework/Foundation")
    ctypes.CDLL("/System/Library/Frameworks/AVFoundation.framework/AVFoundation")
    objc = ctypes.CDLL("/usr/lib/libobjc.A.dylib")
    objc.objc_getClass.argtypes = [ctypes.c_char_p]
    objc.objc_getClass.restype = ctypes.c_void_p
    objc.sel_registerName.argtypes = [ctypes.c_char_p]
    objc.sel_registerName.restype = ctypes.c_void_p

    def message(result_type, *arg_types):
        # Each signature is separate: count and comparison return integers,
        # while Objective-C object and selector values are pointer-sized.
        return ctypes.CFUNCTYPE(result_type, ctypes.c_void_p, ctypes.c_void_p,
                                *arg_types)(("objc_msgSend", objc))

    object_message = message(ctypes.c_void_p)
    object_argument = message(ctypes.c_void_p, ctypes.c_void_p)
    object_at = message(ctypes.c_void_p, ctypes.c_ulong)
    count = message(ctypes.c_ulong)
    utf8 = message(ctypes.c_char_p)
    compare = message(ctypes.c_long, ctypes.c_void_p)
    selector = lambda name: objc.sel_registerName(name.encode("ascii"))
    capture_class = objc.objc_getClass(b"AVCaptureDevice")
    pool_class = objc.objc_getClass(b"NSAutoreleasePool")
    if not capture_class or not pool_class:
        raise RuntimeError("macOS camera discovery is unavailable; use a numeric --camera index.")
    pool = object_message(pool_class, selector("new"))
    try:
        foundation = ctypes.CDLL("/System/Library/Frameworks/AVFoundation.framework/AVFoundation")
        devices = []
        for symbol in ("AVMediaTypeVideo", "AVMediaTypeMuxed"):
            media_type = ctypes.c_void_p.in_dll(foundation, symbol).value
            array = object_argument(capture_class, selector("devicesWithMediaType:"), media_type)
            devices.extend(object_at(array, selector("objectAtIndex:"), i)
                           for i in range(count(array, selector("count"))))
        unique_ids = {device: object_message(device, selector("uniqueID")) for device in devices}
        devices.sort(key=cmp_to_key(lambda a, b: compare(
            unique_ids[a], selector("compare:"), unique_ids[b])))

        def string_property(device, property_name):
            value = object_message(device, selector(property_name))
            raw = utf8(value, selector("UTF8String"))
            return raw.decode("utf-8") if raw else ""

        return [(string_property(device, "localizedName"), string_property(device, "deviceType"))
                for device in devices]
    finally:
        message(None)(pool, selector("drain"))


def list_cameras() -> list[CameraInfo]:
    """List cameras without starting capture. Named selection requires macOS."""
    if sys.platform != "darwin":
        raise RuntimeError("Named camera discovery is available on macOS. Use --camera 0 (or another index).")
    try:
        rows = _mac_camera_rows()
    except (OSError, AttributeError, ValueError) as exc:
        raise RuntimeError("Cannot list macOS cameras. Use a numeric --camera index.") from exc
    cameras = []
    for index, (name, device_type) in enumerate(rows):
        is_desk_view = "deskview" in device_type.lower() or "desk view" in name.lower()
        is_iphone = not is_desk_view and (
            "continuitycamera" in device_type.lower() or "iphone" in name.lower())
        cameras.append(CameraInfo(index, name, cv2.CAP_AVFOUNDATION, is_iphone, is_desk_view))
    return cameras


def resolve_camera(selection: str | int) -> CameraInfo:
    """Resolve 'auto', an index, 'iphone', or a device-name substring.

    Auto prefers a single iPhone, then the first ordinary camera. Explicit
    name requests never fall back to a different camera.
    """
    value = str(selection).strip()
    try:
        index = int(value)
    except ValueError:
        index = None
    if index is not None:
        if index < 0:
            raise ValueError("Camera index must be zero or greater.")
        return CameraInfo(index, f"Camera {index}", cv2.CAP_ANY)
    if not value:
        raise ValueError("Camera name cannot be empty.")
    automatic = value.casefold() == "auto"
    if automatic and sys.platform != "darwin":
        return CameraInfo(0, "Default camera", cv2.CAP_ANY)
    try:
        cameras = list_cameras()
    except RuntimeError:
        if not automatic:
            raise
        print("Camera discovery unavailable; trying default camera 0. "
              "Use --camera iphone to require the iPhone.", file=sys.stderr)
        return CameraInfo(0, "Default camera", cv2.CAP_ANY)
    if automatic:
        iphones = [camera for camera in cameras if camera.is_iphone]
        if len(iphones) == 1:
            return iphones[0]
        if len(iphones) > 1:
            names = ", ".join(f"{camera.index}: {camera.name}" for camera in iphones)
            raise RuntimeError(f"More than one iPhone is available: {names}. Select --camera NAME or INDEX.")
        ordinary = [camera for camera in cameras if not camera.is_desk_view]
        if ordinary:
            return ordinary[0]
        if cameras:
            raise RuntimeError("Only Desk View cameras are available. Select one explicitly with --camera NAME, "
                               "or connect a regular camera.")
        print("macOS did not report any cameras; trying default camera 0.", file=sys.stderr)
        return CameraInfo(0, "Default camera", cv2.CAP_ANY)
    if value.casefold() == "iphone":
        matches = [camera for camera in cameras if camera.is_iphone]
    else:
        matches = [camera for camera in cameras if camera.name.casefold() == value.casefold()]
        if not matches:
            matches = [camera for camera in cameras if value.casefold() in camera.name.casefold()]
    if not matches:
        if value.casefold() == "iphone":
            raise RuntimeError("No iPhone camera is available. Enable Continuity Camera on your iPhone, "
                               "keep it near the Mac or connect it by USB, then run --list-cameras.")
        raise RuntimeError(f"No camera matches {value!r}. Run --list-cameras to see available names.")
    if len(matches) > 1:
        names = ", ".join(f"{camera.index}: {camera.name}" for camera in matches)
        raise RuntimeError(f"More than one camera matches {value!r}: {names}. Select a full name or index.")
    return matches[0]


# An iPhone used as a Continuity Camera often needs a moment after it is
# opened: the first open can fail, and the first reads can come back empty
# while it wakes up. Retry instead of giving up at once.
OPEN_ATTEMPTS = 4
OPEN_RETRY_S = 1.5
READ_GRACE_S = 5.0


def open_camera(choice: CameraInfo):
    """cv2.VideoCapture for the camera, retrying a few times; None if it never opens."""
    import time
    for attempt in range(OPEN_ATTEMPTS):
        capture = cv2.VideoCapture(choice.index, choice.backend)
        if capture.isOpened():
            return capture
        capture.release()
        if attempt + 1 < OPEN_ATTEMPTS:
            print(f"{choice.name} did not open yet; trying again ({attempt + 2}/{OPEN_ATTEMPTS})...",
                  file=sys.stderr)
            time.sleep(OPEN_RETRY_S)
    return None


class ReadGrace:
    """Tolerates empty reads for up to READ_GRACE_S in a row. Call ok() on a
    good frame and failed() on an empty one; failed() is True once the camera
    has been silent too long."""

    def __init__(self, grace_s: float = READ_GRACE_S):
        self.grace_s, self.since, self.warned = grace_s, None, False

    def ok(self):
        if self.warned:
            print("Camera is delivering frames again.", file=sys.stderr)
        self.since, self.warned = None, False

    def failed(self) -> bool:
        import time
        now = time.monotonic()
        if self.since is None:
            self.since = now
        if not self.warned and now - self.since > 0.5:
            print("Camera returned no frames; waiting for it...", file=sys.stderr)
            self.warned = True
        return now - self.since > self.grace_s
