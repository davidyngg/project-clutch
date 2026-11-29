"""Install a tracker for the Godot Hand Tracking plugin (the dock's Install button).

    uv run --no-project --python 3.11 setup_env.py mediapipe --uv /path/to/uv
    uv run --no-project --python 3.11 setup_env.py wilor --uv /path/to/uv
    uv run --no-project --python 3.11 setup_env.py wilor --uv uv --mano ~/Downloads/mano_v1_2.zip

Everything goes in the addon's runtime/ folder (not committed). Each step is
skipped when it is already done, so running it again repairs an install.
Only the standard library is used: uv creates the environments and fetches
Python itself if this machine does not have the right version.

Exit codes: 0 ready, 1 failed, 3 WiLoR is installed but needs the MANO file
(which cannot be downloaded automatically), 130 cancelled.
"""
from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
import zipfile

HERE = Path(__file__).resolve().parent
RUNTIME_DIR = Path(os.environ.get("HAND_TRACKING_RUNTIME") or HERE.parent / "runtime")
WINDOWS = sys.platform == "win32"
READY_MARKER = ".hand-tracking-ready"

MEDIAPIPE_MODEL_URL = ("https://storage.googleapis.com/mediapipe-models/hand_landmarker/"
                       "hand_landmarker/float16/latest/hand_landmarker.task")
WILOR_CODE_URL = "https://github.com/rolpotamias/WiLoR/archive/refs/heads/main.zip"
WILOR_WEIGHTS = {
    "detector.pt": "https://huggingface.co/spaces/rolpotamias/WiLoR/resolve/main/pretrained_models/detector.pt",
    "wilor_final.ckpt": "https://huggingface.co/spaces/rolpotamias/WiLoR/resolve/main/pretrained_models/wilor_final.ckpt",
}
MANO_WEBSITE = "https://mano.is.tue.mpg.de"

TRACKERS = {
    "mediapipe": {"python": "3.11", "venv": "mediapipe-venv", "requirements": "requirements-mediapipe.txt",
                  "check": "import mediapipe, cv2, scipy, numpy"},
    "wilor": {"python": "3.10", "venv": "wilor-venv", "requirements": "requirements-wilor.txt",
              "check": "import torch, smplx, timm, ultralytics, chumpy, cv2, scipy",
              # chumpy's setup.py imports pip, so it builds inside the environment.
              "build_tools": ["pip", "setuptools<81", "wheel"], "no_isolation": ["chumpy"]},
}

current = {"process": None}
cancelled = threading.Event()


class Cancelled(Exception):
    pass


class Failed(Exception):
    pass


def say(text=""):
    print(text, flush=True)


def step(number, total, text):
    say(f"## Step {number}/{total}: {text}")


def watch_stdin():
    """Godot sends "stop" (or closes the pipe) to cancel."""
    try:
        for line in sys.stdin:
            if line.strip().lower() in ("stop", "cancel"):
                break
    except (OSError, ValueError):
        pass
    cancelled.set()
    process = current["process"]
    if process and process.poll() is None:
        process.terminate()


def check_cancel():
    if cancelled.is_set():
        raise Cancelled()


def run(command, **kwargs):
    check_cancel()
    say("$ " + " ".join(str(c) for c in command))
    try:
        process = subprocess.Popen([str(c) for c in command], stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                   text=True, encoding="utf-8", errors="replace", bufsize=1, **kwargs)
    except OSError as error:
        raise Failed(f"Could not run {command[0]}: {error}") from error
    current["process"] = process
    for line in process.stdout:
        say("  " + line.rstrip())
    process.wait()
    current["process"] = None
    check_cancel()
    if process.returncode != 0:
        raise Failed(f"{Path(str(command[0])).name} failed (exit code {process.returncode}).")


def download(url, destination: Path, label=None):
    """Download to a temporary file next to destination, then move it in place."""
    label = label or destination.name
    destination.parent.mkdir(parents=True, exist_ok=True)
    request = urllib.request.Request(url, headers={"User-Agent": "godot-hand-tracking-setup"})
    with tempfile.NamedTemporaryFile(dir=destination.parent, suffix=".download", delete=False) as out:
        tmp = Path(out.name)
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                total = int(response.headers.get("Content-Length") or 0)
                done, shown, started = 0, -1, time.monotonic()
                while True:
                    check_cancel()
                    chunk = response.read(1 << 20)
                    if not chunk:
                        break
                    out.write(chunk)
                    done += len(chunk)
                    if total:
                        percent = int(100 * done / total)
                        if percent // 5 != shown // 5:
                            shown = percent
                            speed = done / max(time.monotonic() - started, 0.1) / 1e6
                            say(f"  {label}: {percent}% of {total / 1e6:.0f} MB ({speed:.1f} MB/s)")
            if total and done != total:
                raise Failed(f"{label} download was cut short; run Install again.")
        except Cancelled:
            out.close()
            tmp.unlink(missing_ok=True)
            raise
        except (OSError, ValueError) as error:
            out.close()
            tmp.unlink(missing_ok=True)
            raise Failed(f"Could not download {label} ({error}). Check the internet connection "
                         "and run Install again.") from error
    os.replace(tmp, destination)


def venv_python(venv: Path) -> Path:
    return venv / ("Scripts/python.exe" if WINDOWS else "bin/python")


def python_works(python: Path) -> bool:
    if not python.exists():
        return False
    try:
        return subprocess.run([str(python), "-c", "import sys"], capture_output=True,
                              timeout=60).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def requirements_hash(path: Path) -> str:
    return hashlib.md5(path.read_bytes()).hexdigest()


def install_environment(uv, name, number, total):
    spec = TRACKERS[name]
    venv = RUNTIME_DIR / spec["venv"]
    python = venv_python(venv)
    requirements = HERE / spec["requirements"]
    (venv / READY_MARKER).unlink(missing_ok=True)
    step(number, total, f"Python {spec['python']} environment ({venv.name})")
    if python_works(python):
        say("  Already there.")
    else:
        run([uv, "venv", "--clear", "--python", spec["python"], venv])
    step(number + 1, total, f"Python packages from {requirements.name} (the first time this can take a while)")
    if spec.get("build_tools"):
        run([uv, "pip", "install", "--python", python, *spec["build_tools"]])
    no_isolation = [arg for name in spec.get("no_isolation", []) for arg in ("--no-build-isolation-package", name)]
    run([uv, "pip", "install", "--python", python, *no_isolation, "-r", requirements])
    say("  Checking the packages load...")
    run([python, "-c", spec["check"]])
    return venv, requirements


def mark_ready(venv: Path, requirements: Path):
    (venv / READY_MARKER).write_text(requirements_hash(requirements) + "\n", encoding="utf-8")


def setup_mediapipe(uv) -> int:
    venv, requirements = install_environment(uv, "mediapipe", 1, 3)
    step(3, 3, "MediaPipe hand model")
    model = HERE / "models" / "hand_landmarker.task"
    if model.is_file() and model.stat().st_size > 1_000_000:
        say("  Already there.")
    else:
        download(MEDIAPIPE_MODEL_URL, model, "hand_landmarker.task")
    mark_ready(venv, requirements)
    say("MediaPipe is ready. Pick it in the Hand Tracking dock and press Start.")
    return 0


def find_mano() -> Path | None:
    project = HERE.parent.parent.parent
    home = Path.home()
    names = ["MANO_RIGHT.pkl", "mano_v1_2/models/MANO_RIGHT.pkl", "models/MANO_RIGHT.pkl"]
    places = [RUNTIME_DIR, RUNTIME_DIR / "mano", project, project / "tracking",
              home / "Downloads", home / "Desktop", home / "Documents"]
    for place in places:
        for name in names:
            candidate = place / name
            if looks_like_mano(candidate):
                return candidate
    return None


def looks_like_mano(path: Path) -> bool:
    try:
        if not path.is_file() or path.stat().st_size < 1_000_000:
            return False
        with path.open("rb") as file:
            return file.read(1) == b"\x80"  # a pickle
    except OSError:
        return False


def install_mano(source: Path, target: Path):
    source = source.expanduser()
    if source.suffix.lower() == ".zip":
        try:
            with zipfile.ZipFile(source) as archive:
                member = next((n for n in archive.namelist() if n.endswith("MANO_RIGHT.pkl")), None)
                if member is None:
                    raise Failed(f"{source.name} has no MANO_RIGHT.pkl inside. Download "
                                 "'Models & Code' from the MANO website.")
                target.parent.mkdir(parents=True, exist_ok=True)
                with archive.open(member) as src, target.open("wb") as dst:
                    shutil.copyfileobj(src, dst)
        except zipfile.BadZipFile as error:
            raise Failed(f"{source.name} is not a valid zip file.") from error
    else:
        if not looks_like_mano(source):
            raise Failed(f"{source} does not look like MANO_RIGHT.pkl.")
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
    say(f"  Copied MANO_RIGHT.pkl from {source}.")


def setup_wilor(uv, mano: Path | None) -> int:
    total = 6
    wilor_dir = RUNTIME_DIR / "WiLoR"
    step(1, total, "WiLoR code")
    if (wilor_dir / "wilor" / "models").is_dir() and (wilor_dir / "pretrained_models" / "model_config.yaml").is_file():
        say("  Already there.")
    else:
        archive = RUNTIME_DIR / "WiLoR-main.zip"
        download(WILOR_CODE_URL, archive, "WiLoR code")
        unpacked = RUNTIME_DIR / "WiLoR-unpack"
        shutil.rmtree(unpacked, ignore_errors=True)
        with zipfile.ZipFile(archive) as zf:
            zf.extractall(unpacked)
        source = next(unpacked.iterdir())
        wilor_dir.mkdir(parents=True, exist_ok=True)
        for item in source.iterdir():  # keep weights and MANO already in wilor_dir
            target = wilor_dir / item.name
            if item.is_dir():
                shutil.copytree(item, target, dirs_exist_ok=True)
            else:
                shutil.copyfile(item, target)
        shutil.rmtree(unpacked, ignore_errors=True)
        archive.unlink(missing_ok=True)
    venv, requirements = install_environment(uv, "wilor", 2, total)
    step(4, total, "WiLoR model weights (about 2.6 GB)")
    for name, url in WILOR_WEIGHTS.items():
        path = wilor_dir / "pretrained_models" / name
        if path.is_file() and path.stat().st_size > 10_000_000:
            say(f"  {name}: already there.")
        else:
            download(url, path, name)
    step(5, total, "Environment check")
    mark_ready(venv, requirements)
    step(6, total, "MANO hand model (manual download)")
    target = wilor_dir / "mano_data" / "MANO_RIGHT.pkl"
    if mano:
        install_mano(mano, target)
    elif looks_like_mano(target):
        say("  Already there.")
    else:
        found = find_mano()
        if found:
            install_mano(found, target)
    if not looks_like_mano(target):
        say("")
        say("WiLoR is installed but needs one file you have to download yourself:")
        say(f"  1. Open {MANO_WEBSITE} and sign up (free, non-commercial licence).")
        say("  2. Go to Download and get 'Models & Code' (mano_v1_2.zip).")
        say("  3. In the Hand Tracking dock press 'Choose MANO file...' and pick that zip")
        say("     or the MANO_RIGHT.pkl inside it (mano_v1_2/models/MANO_RIGHT.pkl).")
        say("NEEDS_MANO")
        return 3
    say("WiLoR is ready. Pick it in the Hand Tracking dock and press Start.")
    say("The first start converts the model for this Mac's Neural Engine (about a minute).")
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("tracker", choices=sorted(TRACKERS))
    parser.add_argument("--uv", default="uv", help="path to uv")
    parser.add_argument("--mano", type=Path, help="MANO_RIGHT.pkl or mano_v1_2.zip to install")
    parser.add_argument("--stdin-control", action="store_true",
                        help='cancel on "stop" or when stdin closes (used by Godot)')
    args = parser.parse_args(argv)
    RUNTIME_DIR.mkdir(parents=True, exist_ok=True)
    (RUNTIME_DIR / ".gdignore").touch()
    if args.stdin_control:
        threading.Thread(target=watch_stdin, daemon=True).start()
    say(f"Installing {args.tracker} into {RUNTIME_DIR}")
    try:
        if args.tracker == "mediapipe":
            return setup_mediapipe(args.uv)
        return setup_wilor(args.uv, args.mano)
    except Cancelled:
        say("Install cancelled. Press Install again to continue where it stopped.")
        return 130
    except Failed as error:
        say(f"ERROR: {error}")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
