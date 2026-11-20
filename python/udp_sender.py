import socket
import json
import subprocess
import sys
from pathlib import Path
import time
import math


def calculate_angle(a, b, c):

    ba = [a[i] - b[i] for i in range(3)]
    bc = [c[i] - b[i] for i in range(3)]

    dot = sum(ba[i] * bc[i] for i in range(3))
    mag_ba = math.sqrt(sum(v * v for v in ba))
    mag_bc = math.sqrt(sum(v * v for v in bc))

    if mag_ba == 0 or mag_bc == 0:
        return 0.0

    cosine = dot / (mag_ba * mag_bc)
    cosine = max(-1.0, min(1.0, cosine))

    return math.acos(cosine)

UDP_IP = "127.0.0.1"
UDP_PORT = 5005

sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)

PROJECT_ROOT = Path(__file__).resolve().parent.parent

process = subprocess.Popen(
    [
        sys.executable,
        str(PROJECT_ROOT / "tracking" / "hand_tracking.py"),
        "--camera", "1"
    ],
    stdout=subprocess.PIPE,
    text=True,
    bufsize=1
)

try:
    for line in process.stdout:
        try:
            data = json.loads(line)

            #Skip frames without a detected hand
            hands = data.get("hands", [])
            if not hands:
                continue


            wrist = hands[0]["landmarks"][0]["normalized"]

            x = wrist["x"]
            y = wrist["y"]
            z = wrist["z"]


            godot_x = (x-0.5) * 4.0
            godot_y = (0.5-y) * 3.0
            godot_z = 0.0

            landmarks = [
                [
                    point["normalized"]["x"],
                    point["normalized"]["y"],
                    point["normalized"]["z"]

                ]
                for point in hands[0]["landmarks"]
            ]

            mcp_angle = calculate_angle(
                landmarks[0],
                landmarks[5],
                landmarks[6]
            )

            pip_angle = calculate_angle(
                landmarks[5],
                landmarks[6],
                landmarks[7]
            )

            dip_angle = calculate_angle(
                landmarks[6],
                landmarks[7],
                landmarks[8]
            )

            mcp_bend = max(0.0, math.pi - mcp_angle)
            pip_bend = max(0.0, math.pi - pip_angle)
            dip_bend = max(0.0, math.pi - dip_angle)

            pose = [0.0] * 45
            pose[2] = -mcp_bend
            pose[5] = -pip_bend
            pose[8] = -dip_bend
            
            message = json.dumps({
                "position": [godot_x, godot_y, godot_z],
                "pose": pose
            })

            sock.sendto(
                message.encode("utf-8"),
                (UDP_IP, UDP_PORT)
            )

            print(
                f"Hand position: "
                f"X={godot_x:2f}, "
                f"Y={godot_y:2f}, "
                f"Z={godot_z:2f}, "
                f"PIP={math.degrees(pip_bend):.1f} degrees, "
                f"DIP={math.degrees(dip_bend):.1f} degrees"
            )

        except (json.JSONDecodeError, KeyError,
                IndexError, TypeError):
            continue

finally:
    process.terminate()
    process.wait()
    sock.close()

