"""Overlay the Godot pose (red, Godot directions at the user's lengths) on
video frames with MediaPipe's 2D landmarks (green), plus a side view of the
Godot hand (camera x right, depth z down toward the camera's far side)."""
import json, sys
import cv2, numpy as np
from score import BONES
dump, video, out = sys.argv[1], sys.argv[2], sys.argv[3]
frames = [int(x) for x in sys.argv[4].split(",")]
rows = {r["frame"]: r for r in json.load(open(dump))}
cap = cv2.VideoCapture(video)
tiles = []
for f in frames:
    r = rows.get(f)
    cap.set(cv2.CAP_PROP_POS_FRAMES, f)
    ok, img = cap.read()
    if r is None or not ok:
        continue
    px, rec = np.array(r["px"]), np.array(r["rec2"])
    for pts, col, th in ((px, (0, 255, 0), 6), (rec, (0, 0, 255), 4)):
        for i, j in BONES:
            cv2.line(img, tuple(map(int, pts[i])), tuple(map(int, pts[j])), col, th, cv2.LINE_AA)
    c0, c1 = px.min(0) - 150, px.max(0) + 150
    x0, y0 = int(max(c0[0], 0)), int(max(c0[1], 0))
    crop = img[y0:int(c1[1]), x0:int(c1[0])]
    crop = cv2.resize(crop, (360, int(360 * crop.shape[0] / max(crop.shape[1], 1))))[:360]
    tile = np.zeros((360, 360 * 2, 3), np.uint8)
    tile[:crop.shape[0], :360] = crop
    # side view: camera x horizontal, camera z (away) vertical (down = away from camera = toward desk)
    cam = np.array(r["cam"]); cam = cam / max(np.linalg.norm(cam[9]), 1e-9) * 90
    for i, j in BONES:
        p = lambda k: (int(540 + cam[k][0]), int(180 + cam[k][2]))
        cv2.line(tile, p(i), p(j), (0, 0, 255) if i else (200, 200, 200), 3, cv2.LINE_AA)
    cv2.putText(tile, f"f{f} tip_err {r['tip_err']:.0f}%", (5, 25), cv2.FONT_HERSHEY_SIMPLEX, 0.7, (0, 255, 255), 2)
    cv2.putText(tile, "side view (down=toward desk)", (375, 25), cv2.FONT_HERSHEY_SIMPLEX, 0.5, (200, 200, 200), 1)
    tiles.append(tile)
cols = 2
while len(tiles) % cols: tiles.append(np.zeros_like(tiles[0]))
grid = np.vstack([np.hstack(tiles[i:i + cols]) for i in range(0, len(tiles), cols)])
cv2.imwrite(out, grid)
