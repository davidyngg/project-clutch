import cv2
import mediapipe as mp
import socket

# -------------------------
# Connect Python to Godot
# -------------------------

sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)

# Cube movement
GODOT_ADDRESS = ("127.0.0.1", 4242)

# MANO finger movement
FINGER_ADDRESS = ("127.0.0.1", 4243)


# -------------------------
# MediaPipe setup
# -------------------------

mp_hands = mp.solutions.hands

hands = mp_hands.Hands(
    max_num_hands=1,
    min_detection_confidence=0.5,
    min_tracking_confidence=0.5
)

draw = mp.solutions.drawing_utils


# -------------------------
# Calculate index finger bend
# -------------------------

def finger_bend(hand):

    # Index finger landmarks
    mcp = hand.landmark[5]
    tip = hand.landmark[8]

    # Distance between fingertip and finger base
    distance = (
        (tip.x - mcp.x) ** 2
        + (tip.y - mcp.y) ** 2
    ) ** 0.5

    # Convert distance into rotation amount
    bend = (0.30 - distance) * 8

    # Limit rotation between 0 and 1.5 radians
    bend = max(0.0, min(1.5, bend))

    return bend


# -------------------------
# Start webcam
# -------------------------

camera = cv2.VideoCapture(0)

while True:

    success, frame = camera.read()

    if not success:
        break

    # Mirror webcam
    frame = cv2.flip(frame, 1)

    # Convert image for MediaPipe
    rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)

    # Detect hand
    results = hands.process(rgb)

    if results.multi_hand_landmarks:

        for hand in results.multi_hand_landmarks:

            # Index fingertip position
            index_tip = hand.landmark[8]

            x = index_tip.x
            y = index_tip.y
            z = index_tip.z

            # Send XYZ to Godot
            position_message = f"{x},{y},{z}"

            sock.sendto(
                position_message.encode(),
                GODOT_ADDRESS
            )

            # Calculate index finger bend
            bend = finger_bend(hand)

            # Send bend to MANO
            finger_message = str(bend)

            sock.sendto(
                finger_message.encode(),
                FINGER_ADDRESS
            )

            # Print tracking data
            print(
                f"X={x:.2f} "
                f"Y={y:.2f} "
                f"Z={z:.2f} "
                f"Bend={bend:.2f}"
            )

            # Draw hand landmarks
            draw.draw_landmarks(
                frame,
                hand,
                mp_hands.HAND_CONNECTIONS
            )

    # Show webcam
    cv2.imshow(
        "Project Clutch - Hand Tracking",
        frame
    )

    # Press Q to quit
    if cv2.waitKey(1) & 0xFF == ord("q"):
        break


# -------------------------
# Clean up
# -------------------------

camera.release()
hands.close()
sock.close()
cv2.destroyAllWindows()