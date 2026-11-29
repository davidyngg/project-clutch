"""Commands from Godot to a running tracker, over UDP on 127.0.0.1.

The trackers listen on their data port + 1 (5006 by default). Godot's
HandTracker sends "reset_depth" there when K is pressed in the game, which
does what K does in the tracker's preview window.
"""
from __future__ import annotations

import socket
import sys
import threading

COMMANDS = ("reset_depth",)


def control_port(data_port: int) -> int:
    return data_port + 1


def listen(port: int, on_command) -> bool:
    """Call on_command(name) from a background thread for each command.
    Returns False (and keeps the tracker running) if the port is taken."""
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.bind(("127.0.0.1", port))
    except OSError as error:
        print(f"Godot controls unavailable: UDP port {port} is in use ({error}).", file=sys.stderr)
        sock.close()
        return False

    def run():
        while True:
            try:
                data, _ = sock.recvfrom(1024)
            except OSError:
                return
            command = data.decode("utf-8", "replace").strip().lower()
            if command in COMMANDS:
                on_command(command)

    threading.Thread(target=run, daemon=True).start()
    return True
