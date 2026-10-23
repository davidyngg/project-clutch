import socket
import json
import time

UDP_IP = "127.0.0.1"
UDP_PORT = 5005


sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)


while True:
    for angle in [0.0, 1.0]:
        pose = [0.0] * 45
        pose[0] = angle
        pose[1] = angle
        pose[2] = angle
        message = json.dumps({"pose": pose})
        sock.sendto(message.encode("utf-8"), (UDP_IP, UDP_PORT))
        print("Sent hand pose data")
        time.sleep(1)
