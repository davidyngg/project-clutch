import socket
import json
import time

UDP_IP = "127.0.0.1"
UDP_PORT = 5005
SEND_RATE = 30
angle = 0.0
direction = 1


sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)


while True:
   
    pose = [0.0] * 45
    pose[0] = angle
    pose[1] = angle
    pose[2] = angle
    message = json.dumps({"pose": pose})
    sock.sendto(message.encode("utf-8"), (UDP_IP, UDP_PORT))
    print("Sent hand pose data")

    angle += 0.02 * direction
    if angle >= 1.0:
        direction = -1

    elif angle <= 0.0:
        direction = 1
    time.sleep(1/ SEND_RATE)
