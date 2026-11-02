"""Download Google's Hand Landmarker model once, without requiring MediaPipe."""

import argparse
from pathlib import Path
import shutil
import sys
import tempfile
import urllib.request
import zipfile

MODEL_URL = (
    "https://storage.googleapis.com/mediapipe-models/hand_landmarker/"
    "hand_landmarker/float16/1/hand_landmarker.task"
)
DEFAULT_MODEL = Path(__file__).resolve().parent / "models" / "hand_landmarker.task"


def download_model(destination: Path) -> Path:
    if destination.is_file():
        return destination
    destination.parent.mkdir(parents=True, exist_ok=True)
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(dir=destination.parent, suffix=".download", delete=False) as output:
            temporary = Path(output.name)
            with urllib.request.urlopen(MODEL_URL, timeout=60) as response:
                shutil.copyfileobj(response, output)
        # Reject incomplete downloads or HTML error pages before publishing.
        with zipfile.ZipFile(temporary) as archive:
            expected = {"hand_detector.tflite", "hand_landmarks_detector.tflite"}
            if not expected.issubset(archive.namelist()) or archive.testzip() is not None:
                raise ValueError("Downloaded model bundle is incomplete or corrupt")
        temporary.replace(destination)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)
    return destination


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", type=Path, default=DEFAULT_MODEL)
    args = parser.parse_args()
    try:
        print(f"Model ready: {download_model(args.model)}")
    except (OSError, ValueError, zipfile.BadZipFile) as exc:
        print(f"Model download failed: {exc}", file=sys.stderr)
        raise SystemExit(1)
