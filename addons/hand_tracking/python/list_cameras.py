"""Print the cameras the trackers can use, as one JSON line for the Godot dock.

{"cameras": [{"index": 0, "name": "...", "is_iphone": false}], "error": null}
Listing does not open any camera.
"""
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))


def main() -> int:
    cameras, error = [], None
    try:
        from camera_selection import list_cameras
        cameras = [{"index": c.index, "name": c.name, "is_iphone": c.is_iphone,
                    "is_desk_view": c.is_desk_view} for c in list_cameras()]
    except Exception as exc:  # noqa: BLE001 - reported to the dock instead
        error = str(exc)
    print(json.dumps({"cameras": cameras, "error": error}))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
