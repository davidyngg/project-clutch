"""Run a tracker for the Godot Hand Tracking plugin and stop it cleanly.

    <env python> launcher.py [--detach] -- udp_sender.py --camera iphone ...

Godot can only hard-kill the processes it starts, which would leave the
tracker's own child process (and the camera) running. So Godot starts this
launcher instead. It runs the tracker in its own process group, copies the
tracker's output to its stdout and to runtime/tracker.log, records itself in
runtime/tracker.json (so the editor dock and a running game can see and stop
each other's tracker) and stops the whole group when any of these happens:

  * "stop" arrives on stdin, or stdin closes (Godot quit or crashed),
  * SIGTERM or SIGINT,
  * the process that started it exits.

With --detach only "stop" and the signals count, so the tracker outlives the
game that started it (the dock can stop it later).

Stopping sends Ctrl+C to the tracker so it saves and releases the camera,
then SIGTERM and SIGKILL if it does not exit within a few seconds.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import threading
import time

HERE = Path(__file__).resolve().parent
RUNTIME_DIR = Path(os.environ.get("HAND_TRACKING_RUNTIME") or HERE.parent / "runtime")
STATE_FILE = RUNTIME_DIR / "tracker.json"
LOG_FILE = RUNTIME_DIR / "tracker.log"
WINDOWS = sys.platform == "win32"


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--detach", action="store_true",
                        help="keep running when stdin closes or the parent exits")
    parser.add_argument("--label", default="", help="shown in the dock, such as 'WiLoR'")
    parser.add_argument("--owner", default="", help="who started it (editor or game)")
    parser.add_argument("command", nargs=argparse.REMAINDER,
                        help="the tracker script and its arguments, after --")
    args = parser.parse_args(argv)
    if args.command[:1] == ["--"]:
        args.command = args.command[1:]
    if not args.command:
        parser.error("give the tracker script after --")
    return args


class Output:
    """Lines to stdout (while someone reads it) and to the log file."""

    def __init__(self):
        RUNTIME_DIR.mkdir(parents=True, exist_ok=True)
        # Keep the previous run's output too, to see why a start failed.
        if LOG_FILE.exists():
            os.replace(LOG_FILE, LOG_FILE.with_name("tracker.previous.log"))
        self.log = LOG_FILE.open("w", encoding="utf-8", buffering=1)
        self.stdout_ok = True
        self.lock = threading.Lock()

    def __call__(self, text: str):
        with self.lock:
            self.log.write(text + "\n")
            if self.stdout_ok:
                try:
                    sys.stdout.write(text + "\n")
                    sys.stdout.flush()
                except (BrokenPipeError, OSError, ValueError):
                    self.stdout_ok = False  # the reader went away (detached)


def write_state(args, child):
    state = {"pid": os.getpid(), "tracker_pid": child.pid, "label": args.label,
             "owner": args.owner, "command": args.command, "started": time.time()}
    tmp = STATE_FILE.with_suffix(".tmp")
    tmp.write_text(json.dumps(state), encoding="utf-8")
    os.replace(tmp, STATE_FILE)


def clear_state():
    try:
        if json.loads(STATE_FILE.read_text(encoding="utf-8")).get("pid") == os.getpid():
            STATE_FILE.unlink()
    except (OSError, ValueError):
        pass


def stop_child(child, say):
    if child.poll() is not None:
        return
    steps = [(signal.CTRL_BREAK_EVENT if WINDOWS else signal.SIGINT, 6.0),
             (None if WINDOWS else signal.SIGTERM, 3.0)]
    for sig, wait in steps:
        try:
            if WINDOWS:
                child.send_signal(sig) if sig is not None else child.terminate()
            else:
                os.killpg(child.pid, sig)
        except (OSError, ProcessLookupError):
            pass
        try:
            child.wait(wait)
            return
        except subprocess.TimeoutExpired:
            continue
    say("Tracker did not stop; killing it.")
    try:
        if WINDOWS:
            child.kill()
        else:
            os.killpg(child.pid, signal.SIGKILL)
    except (OSError, ProcessLookupError):
        pass
    child.wait()


def main(argv=None) -> int:
    args = parse_args(argv)
    say = Output()
    stop = threading.Event()
    reason = {"text": ""}

    def request_stop(text):
        if not stop.is_set():
            reason["text"] = text
            stop.set()

    for sig in [signal.SIGTERM, signal.SIGINT] + ([] if WINDOWS else [signal.SIGHUP]):
        signal.signal(sig, lambda *_: request_stop("Stop requested."))

    env = dict(os.environ, PYTHONUNBUFFERED="1", HAND_TRACKING_RUNTIME=str(RUNTIME_DIR))
    command = [sys.executable, "-u", *args.command]
    kwargs = {"creationflags": subprocess.CREATE_NEW_PROCESS_GROUP} if WINDOWS else {"start_new_session": True}
    try:
        child = subprocess.Popen(command, cwd=HERE, env=env, stdin=subprocess.DEVNULL,
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                 text=True, encoding="utf-8", errors="replace", bufsize=1, **kwargs)
    except OSError as error:
        say(f"Could not start the tracker: {error}")
        return 1
    write_state(args, child)
    say(f"Started {args.label or Path(args.command[0]).name} (process {child.pid}).")

    def relay():
        for line in child.stdout:
            say(line.rstrip("\n"))
        stop.set()  # the tracker exited by itself

    def read_stdin():
        try:
            for line in sys.stdin:
                if line.strip().lower() in ("stop", "quit"):
                    request_stop("Stop requested.")
                    return
        except (OSError, ValueError):
            pass
        if not args.detach:
            request_stop("Godot closed; stopping the tracker.")

    threading.Thread(target=relay, daemon=True).start()
    threading.Thread(target=read_stdin, daemon=True).start()
    parent = os.getppid()
    try:
        while not stop.wait(0.5):
            if not args.detach and not WINDOWS and os.getppid() != parent:
                request_stop("Godot exited; stopping the tracker.")
    finally:
        if reason["text"]:
            say(reason["text"])
        stop_child(child, say)
        code = child.returncode
        say(f"Tracker stopped (exit code {code}).")
        clear_state()
    return code if code and code > 0 else 0


if __name__ == "__main__":
    raise SystemExit(main())
