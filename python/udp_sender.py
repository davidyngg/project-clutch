import socket
import json
import subprocess
import sys
from pathlib import Path
import time
import math
import numpy as np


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

def normalize_vector(v):
    length = np.linalg.norm(v)

    if length < 0.000001:
        return None

    return v / length


def calculate_palm_orientation(landmarks):
    # Stable palm landmarks:
    # 0  = wrist
    # 5  = index MCP
    # 9  = middle MCP
    # 13 = ring MCP
    # 17 = pinky MCP

    palm_ids = [0, 5, 9, 13, 17]

    points = []

    for landmark_id in palm_ids:
        point = landmarks[landmark_id]["world_meters"]

        points.append([
            float(point["x"]),
            float(point["y"]),
            float(point["z"])
        ])

    points = np.array(points, dtype=float)

    # Find the best-fit plane through all 5 palm points
    center = np.mean(points, axis=0)
    centered = points - center

    _, _, vh = np.linalg.svd(centered)

    palm_normal = normalize_vector(vh[-1])
    if palm_normal is None:
        return None

    wrist = points[0]
    index = points[1]
    middle = points[2]
    pinky = points[4]

    # Make sure normal always faces the same direction
    reference_normal = normalize_vector(
        np.cross(index - wrist, pinky - wrist)
    )

    if reference_normal is not None:
        if np.dot(palm_normal, reference_normal) < 0:
            palm_normal = -palm_normal

    # X axis = across the palm
    palm_x = normalize_vector(index - pinky)
    if palm_x is None:
        return None

    # Keep X perfectly inside the palm plane
    palm_x = normalize_vector(
        palm_x - np.dot(palm_x, palm_normal) * palm_normal
    )

    if palm_x is None:
        return None

    # Y axis = wrist toward fingers
    palm_y = normalize_vector(
        np.cross(palm_normal, palm_x)
    )

    if palm_y is None:
        return None

    forward = normalize_vector(middle - wrist)

    if forward is not None and np.dot(palm_y, forward) < 0:
        palm_x = -palm_x
        palm_y = -palm_y

    return {
        "x": palm_x.tolist(),
        "y": palm_y.tolist(),
        "z": palm_normal.tolist()
    }

UDP_IP = "127.0.0.1"
UDP_PORT = 5005

sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)

PROJECT_ROOT = Path(__file__).resolve().parent.parent

process = subprocess.Popen(
    [
        sys.executable,
        str(PROJECT_ROOT / "tracking" / "hand_tracking.py"),
        "--camera", "0"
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

            palm_orientation = calculate_palm_orientation(
                hands[0]["landmarks"]
            )

            if palm_orientation is not None:
                print("Palm orientation:", palm_orientation)


            wrist = hands[0]["landmarks"][0]["normalized"]

            x = wrist["x"]
            y = wrist["y"]
            z = wrist["z"]


            godot_x = (x-0.5) * 4.0
            godot_y = (0.5-y) * 3.0
            depth = hands[0].get("calibrated_depth", {})
            depth_ratio = depth.get("depth_change_ratio")

            if depth_ratio is None:
                godot_z = 0.0
            else:
                godot_z = -float(depth_ratio) * 4.0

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

            #Middle finger angles

            middle_mcp_angle = calculate_angle(
                            landmarks[0],   # Wrist
                            landmarks[9],   # Middle MCP
                            landmarks[10]   # Middle PIP
                        )
            
            middle_pip_angle = calculate_angle(
                landmarks[9],   # Middle MCP
                landmarks[10],  # Middle PIP
                landmarks[11]   # Middle DIP
            )

            middle_dip_angle = calculate_angle(
                landmarks[10],  # Middle PIP
                landmarks[11],  # Middle DIP
                landmarks[12]   # Middle TIP
            )

            # RING FINGER ANGLES

            ring_mcp_angle = calculate_angle(
                landmarks[0],   # Wrist
                landmarks[13],  # Ring MCP
                landmarks[14]   # Ring PIP
            )

            ring_pip_angle = calculate_angle(
                landmarks[13],  # Ring MCP
                landmarks[14],  # Ring PIP
                landmarks[15]   # Ring DIP
            )

            ring_dip_angle = calculate_angle(
                landmarks[14],  # Ring PIP
                landmarks[15],  # Ring DIP
                landmarks[16]   # Ring TIP
            )

            # PINKY FINGER ANGLES

            pinky_mcp_angle = calculate_angle(
                landmarks[0],   # Wrist
                landmarks[17],  # Pinky MCP
                landmarks[18]   # Pinky PIP
            )

            pinky_pip_angle = calculate_angle(
                landmarks[17],  # Pinky MCP
                landmarks[18],  # Pinky PIP
                landmarks[19]   # Pinky DIP
            )

            pinky_dip_angle = calculate_angle(
                landmarks[18],  # Pinky PIP
                landmarks[19],  # Pinky DIP
                landmarks[20]   # Pinky TIP
            )

            # THUMB ANGLES

            thumb_mcp_angle = calculate_angle(
                landmarks[1],  # Thumb CMC
                landmarks[2],  # Thumb MCP
                landmarks[3]   # Thumb IP
            )

            thumb_ip_angle = calculate_angle(
                landmarks[2],  # Thumb MCP
                landmarks[3],  # Thumb IP
                landmarks[4]   # Thumb TIP
            )
            

            raw_mcp_bend = max(0.0, math.pi - mcp_angle)
            raw_pip_bend = max(0.0, math.pi - pip_angle)
            raw_dip_bend = max(0.0, math.pi - dip_angle)


            middle_mcp_bend = max(
                0.0, math.pi - middle_mcp_angle - math.radians(10)
            )

            middle_pip_bend = max(
                0.0, math.pi - middle_pip_angle - math.radians(5)
            )

            middle_dip_bend = max(
                0.0, math.pi - middle_dip_angle - math.radians(5)
            )

            # RING FINGER BENDING

            ring_mcp_bend = max(
                0.0, math.pi - ring_mcp_angle - math.radians(10)
            )

            ring_pip_bend = max(
                0.0, math.pi - ring_pip_angle - math.radians(5)
            )

            ring_dip_bend = max(
                0.0, math.pi - ring_dip_angle - math.radians(5)
            )

            # PINKY FINGER BENDING

            pinky_mcp_bend = max(
                0.0, math.pi - pinky_mcp_angle - math.radians(10)
            )

            pinky_pip_bend = max(
                0.0, math.pi - pinky_pip_angle - math.radians(5)
            )

            pinky_dip_bend = max(
                0.0, math.pi - pinky_dip_angle - math.radians(5)
            )

            # THUMB BENDING

            thumb_mcp_bend = max(
                0.0, math.pi - thumb_mcp_angle - math.radians(5)
            )

            thumb_ip_bend = max(
                0.0, math.pi - thumb_ip_angle - math.radians(5)
            )

            mcp_offset = math.radians(10)
            pip_offset = math.radians(5)
            dip_offset = math.radians(5)
            
            mcp_bend = max(0.0, raw_mcp_bend - mcp_offset)
            pip_bend = max(0.0, raw_pip_bend - pip_offset)
            dip_bend = max(0.0, raw_dip_bend - dip_offset)


            

            
            pose = [0.0] * 45

            pose[2] = -mcp_bend
            pose[5] = -pip_bend
            pose[8] = -dip_bend

            # MIDDLE FINGER
            pose[11] = -middle_mcp_bend
            pose[14] = -middle_pip_bend
            pose[17] = -middle_dip_bend

            # RING FINGER
            pose[29] = -ring_mcp_bend
            pose[32] = -ring_pip_bend
            pose[35] = -ring_dip_bend

            # PINKY FINGER
            pose[20] = -pinky_mcp_bend
            pose[23] = -pinky_pip_bend
            pose[26] = -pinky_dip_bend

            # THUMB - test X-axis on MCP joint
            pose[36] = 0.0
            pose[37] = thumb_mcp_bend * 0.5
            pose[38] = 0.0

            pose[39] = 0.0
            pose[40] = thumb_mcp_bend
            pose[41] = 0.0

            pose[42] = 0.0
            pose[43] = thumb_ip_bend
            pose[44] = 0.0



            message = json.dumps({
                "position": [godot_x, godot_y, godot_z],
                "pose": pose,
                "orientation": palm_orientation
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

