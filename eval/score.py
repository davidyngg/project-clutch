"""Score Godot hand poses against the real video.

Ground truth is the camera image: MediaPipe's 2D landmarks (accurate in x/y).
For each frame the Godot hand's bone directions (exported by eval/replay.gd
and mapped back into camera axes) are chained from the wrist using the
user's own bone lengths, projected orthographically into the image, and
compared with the 2D landmarks. Lengths and the pixel scale come from
MediaPipe's metric world landmarks (median bone lengths over the clip and a
per-frame weak-perspective fit), so the score measures pose, not the MANO
model's proportions.

Metrics (lower is better unless noted):
  joint_err   mean 2D joint error, % of the user's palm length
  tip_err     mean fingertip error, % palm length
  pck20       % of joints within 20% palm length (higher is better)
  dir_err     mean in-image bone direction error (deg) for bones seen at
              least 40% of their length in both video and Godot
  palm_flip   % of frames where Godot shows the other side of the palm
  jitter      mean frame-to-frame bone direction change in Godot minus the
              same in the video (deg/frame), >0 means extra shake
"""
from __future__ import annotations
import argparse, json, math, sys
import numpy as np
from scipy.optimize import least_squares
from scipy.spatial.transform import Rotation

BONES = [(0, 1), (1, 2), (2, 3), (3, 4), (0, 5), (5, 6), (6, 7), (7, 8), (0, 9), (9, 10), (10, 11),
         (11, 12), (0, 13), (13, 14), (14, 15), (15, 16), (0, 17), (17, 18), (18, 19), (19, 20)]
TIPS = [4, 8, 12, 16, 20]
VIEWS_INV = {  # egocentric [right, up, forward] -> camera [x right, y down, z away]
    "overhead": lambda e: np.stack([-e[..., 0], e[..., 2], -e[..., 1]], -1),
    "front": lambda e: np.stack([-e[..., 0], -e[..., 1], -e[..., 2]], -1),
}


def load_video(path):
    frames = {}
    for line in open(path):
        r = json.loads(line)
        hands = {}
        for h in r["hands"]:
            lm = h["landmarks"]
            px = np.array([[p["normalized"]["x"] * r["image_width"], p["normalized"]["y"] * r["image_height"]] for p in lm])
            w = np.array([[p["world_meters"]["x"], p["world_meters"]["y"], p["world_meters"]["z"]] for p in lm])
            hands.setdefault("all", []).append((px, w))
        frames[int(r["frame_idx"])] = hands.get("all", [])
    return frames


PALM = [0, 5, 9, 13, 17]


def palm_scale(px, template):
    """Pixels per palm length: the flat palm template's affine fit to the
    image; a tilted palm shrinks along one axis only, so the larger singular
    value is the scale."""
    seen = px[PALM] - px[PALM].mean(0)
    A, *_ = np.linalg.lstsq(template, seen, rcond=None)
    return float(np.linalg.svd(A, compute_uv=False)[0])


def fit_scale(px, w):
    """Weak perspective: px ~ s * (R w)[:2] + t. Returns s (pixels/meter)."""
    idx = [0, 5, 9, 13, 17]  # the palm is the most rigid part of world_meters
    px, w = px[idx], w[idx]
    pc = px - px.mean(0); wc = w - w.mean(0)
    def res(p):
        R = Rotation.from_rotvec(p[:3]).as_matrix()
        return (np.exp(p[3]) * (wc @ R.T)[:, :2] - pc).ravel()
    s0 = np.linalg.norm(pc) / max(np.linalg.norm(wc[:, :2]), 1e-9)
    sol = least_squares(res, np.r_[0, 0, 0, math.log(s0)])
    return float(np.exp(sol.x[3]))


# Poses read off the test video by eye, used ONLY to score 3D plausibility
# (depth cannot be checked from the image alone). Frame ranges, inclusive.
POSES = [
    (0, 330, "flat"), (500, 680, "flat"), (2640, 2770, "flat"),
    (790, 860, "fist"), (1260, 1340, "fist"), (1440, 1520, "fist"), (2570, 2600, "fist"),
    (1680, 1800, "peace"),
]
FINGERS = [(1, 2, 3, 4), (5, 6, 7, 8), (9, 10, 11, 12), (13, 14, 15, 16), (17, 18, 19, 20)]


def finger_flexion(p, handedness):
    """Per finger: (base, middle, end) joint flexion in degrees, positive
    toward the palm. The base angle is against the palm's finger direction
    (the thumb's against wrist -> thumb base)."""
    sign = 1.0 if handedness == "Right" else -1.0
    unit = lambda v: v / max(np.linalg.norm(v), 1e-9)
    across = unit(p[5] - p[17])  # flexion axis for the fingers
    along = unit(p[9] - p[0])
    out = []
    for k, (a, b, c, d) in enumerate(FINGERS):
        base = unit(p[a] - p[0]) if k == 0 else along
        segs = [unit(p[b] - p[a]), unit(p[c] - p[b]), unit(p[d] - p[c])]
        if k == 0:
            axis = unit(np.cross(segs[0], segs[1])) if np.linalg.norm(np.cross(segs[0], segs[1])) > 1e-3 else across
        else:
            axis = across
        angs = []
        for u, v in ((base, segs[0]), (segs[0], segs[1]), (segs[1], segs[2])):
            ang = math.degrees(math.acos(np.clip(np.dot(u, v), -1, 1)))
            s_ = np.sign(np.dot(np.cross(u, v), axis) * sign) if k else 1.0
            angs.append(ang * (s_ if s_ != 0 else 1.0))
        out.append(angs)
    return out


def pose_matches(label, flex):
    pip = [flex[k][1] + flex[k][2] for k in range(1, 5)]  # middle + end joints
    tot = [flex[k][0] + flex[k][1] + flex[k][2] for k in range(1, 5)]
    straight = lambda x: abs(x) < 40.0
    curled = lambda x: x > 130.0
    if label == "flat":
        return all(straight(x) for x in pip) and all(abs(flex[k][0]) < 45.0 for k in range(1, 5))
    if label == "fist":
        return all(curled(x) for x in tot)
    if label == "peace":
        return straight(pip[0]) and straight(pip[1]) and curled(tot[2]) and curled(tot[3])
    return True


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("video_jsonl"); ap.add_argument("godot_jsonl")
    ap.add_argument("--view", default="overhead")
    ap.add_argument("--calib-until", type=int, default=200, help="frames before this show a flat hand")
    ap.add_argument("--per-bin", type=int, default=0, help="also print metrics per N frames")
    ap.add_argument("--camera-frame", action="store_true")
    ap.add_argument("--dump", help="write per-frame metrics JSON here")
    a = ap.parse_args()
    video = load_video(a.video_jsonl)
    if a.camera_frame:  # joints already in camera axes (sender-only evaluation)
        V, to_cam = np.eye(3), (lambda e: e)
    else:
        vb = json.load(open(a.godot_jsonl + ".view.json"))
        V = np.array([vb["x"], vb["y"], vb["z"]])  # rows: world dirs of right, up, forward
        to_cam = VIEWS_INV[a.view]

    # User proportions from the video itself: the first frames show the hand
    # flat on the desk with straight fingers (like the tracker's K calibration).
    calib = [hs[0][0] for f, hs in sorted(video.items()) if f < a.calib_until and len(hs) == 1]
    tmpl, lens = [], []
    for px in calib:
        wrist, along = px[0], px[9] - px[0]
        pl = np.linalg.norm(along); along = along / pl
        across = np.array([-along[1], along[0]])
        palm = px[PALM] - wrist
        tmpl.append(np.column_stack([palm @ across, palm @ along]) / pl)
        lens.append([np.linalg.norm(px[j] - px[i]) / pl for i, j in BONES])
    TEMPLATE = np.median(tmpl, 0); TEMPLATE -= TEMPLATE.mean(0)
    L = np.median(lens, 0)  # in palm lengths (wrist -> middle knuckle)

    rows = []
    prev = None
    for line in open(a.godot_jsonl):
        g = json.loads(line)
        f = int(g["frame_idx"])
        vh = video.get(f, [])
        if len(vh) != 1 or len(g["hands"]) != 1:
            prev = None
            continue
        px, w = vh[0]
        J = np.array(g["hands"][0]["joints"])
        cam = to_cam((J - J[0]) @ V.T)  # camera axes, relative to wrist
        s = palm_scale(px, TEMPLATE)  # pixels per palm length
        palm_px = s
        # Chain Godot directions with user lengths.
        rec = np.zeros((21, 3))
        dirs = np.zeros((len(BONES), 3))
        for b, (i, j) in enumerate(BONES):
            d = cam[j] - cam[i]
            d /= max(np.linalg.norm(d), 1e-9)
            dirs[b] = d
            rec[j] = rec[i] + d * L[b] * s
        rec2 = rec[:, :2] + px[0]
        # Fingers alone: each chain from its observed knuckle (thumb: wrist).
        ferr = []
        for chain in FINGERS:
            start = 0 if chain[0] == 1 else chain[0]
            p = px[start].copy()
            prev_j = start
            for j in (chain if chain[0] == 1 else chain[1:]):
                b = BONES.index((prev_j, j))
                p = p + dirs[b, :2] * L[b] * s
                ferr.append(np.linalg.norm(p - px[j]) / palm_px * 100)
                prev_j = j
        err = np.linalg.norm(rec2 - px, axis=1) / palm_px * 100
        # Direction error for clearly visible bones.
        derr = []
        for b, (i, j) in enumerate(BONES):
            v2 = px[j] - px[i]
            fv = np.linalg.norm(v2) / (s * L[b])
            fg = np.linalg.norm(dirs[b, :2])
            if fv > 0.4 and fg > 0.4:
                c = np.dot(v2, dirs[b, :2]) / (np.linalg.norm(v2) * fg)
                derr.append(math.degrees(math.acos(np.clip(c, -1, 1))))
        def chir(p):
            a_, b_ = p[5] - p[0], p[17] - p[0]
            return a_[0] * b_[1] - a_[1] * b_[0]
        cv, cg = chir(px), chir(rec2)
        palm_vis = abs(cv) / palm_px**2 > 0.08  # skip edge-on palms
        flip = palm_vis and np.sign(cv) != np.sign(cg)
        vdirs = np.array([(px[j] - px[i]) / max(np.linalg.norm(px[j] - px[i]), 1e-9) for i, j in BONES])
        jit = None
        if prev is not None and prev[0] == f - 3:
            gch = np.degrees(np.arccos(np.clip(np.sum(dirs * prev[1], 1), -1, 1)))
            # video change measured in 2D; Godot in 3D -> compare 2D for fairness
            g2 = dirs[:, :2] / np.maximum(np.linalg.norm(dirs[:, :2], axis=1, keepdims=True), 1e-9)
            p2 = prev[1][:, :2] / np.maximum(np.linalg.norm(prev[1][:, :2], axis=1, keepdims=True), 1e-9)
            gch2 = np.degrees(np.arccos(np.clip(np.sum(g2 * p2, 1), -1, 1)))
            vch = np.degrees(np.arccos(np.clip(np.sum(vdirs * prev[2], 1), -1, 1)))
            jit = float(np.mean(gch2) - np.mean(vch))
        # Whole-hand turn since the last frame (palm axes from Godot's joints).
        def axes(p):
            al = p[[5, 9, 13, 17]].mean(0) - p[0]; al /= np.linalg.norm(al)
            ac = p[5] - p[17]; ac -= al * (ac @ al); ac /= np.linalg.norm(ac)
            return np.column_stack([ac, al, np.cross(ac, al)])
        A = axes(cam)
        turn = None
        if prev is not None and prev[0] == f - 3:
            turn = math.degrees(math.acos(np.clip((np.trace(prev[3].T @ A) - 1) / 2, -1, 1)))
        prev = (f, dirs, vdirs, A)
        flex = finger_flexion(cam, g["hands"][0]["handedness"])
        hyper = bool(min(min(fl[1], fl[2]) for fl in flex) < -20.0)
        label = next((lab for lo, hi, lab in POSES if lo <= f <= hi), None)
        pose_ok = None if label is None else bool(pose_matches(label, flex))
        rows.append(dict(frame=f, joint_err=float(err[1:].mean()), finger_err=float(np.mean(ferr)), tip_err=float(err[TIPS].mean()),
                         pck20=float((err[1:] < 20).mean() * 100), dir_err=float(np.mean(derr)) if derr else None,
                         palm_flip=bool(flip), hyper=hyper, turn=turn, pose=label, pose_ok=pose_ok,
                         flex=[[round(x) for x in fl] for fl in flex], palm_vis=bool(palm_vis), jitter=jit,
                         per_joint=[round(float(e), 1) for e in err], rec2=rec2.tolist(), px=px.tolist(), cam=cam.tolist()))

    def summary(rs):
        de = [r["dir_err"] for r in rs if r["dir_err"] is not None]
        ji = [r["jitter"] for r in rs if r["jitter"] is not None]
        pv = [r for r in rs if r["palm_vis"]]
        return (f"joint_err={np.mean([r['joint_err'] for r in rs]):5.1f}%  "
                f"finger_err={np.mean([r['finger_err'] for r in rs]):5.1f}%  "
                f"tip_err={np.mean([r['tip_err'] for r in rs]):5.1f}%  "
                f"p90_tip={np.percentile([r['tip_err'] for r in rs], 90):5.1f}%  "
                f"pck20={np.mean([r['pck20'] for r in rs]):5.1f}%  "
                f"dir_err={np.mean(de) if de else float('nan'):5.1f}deg  "
                f"palm_flip={100*np.mean([r['palm_flip'] for r in pv]) if pv else 0:4.1f}%  "
                f"jitter={np.mean(ji) if ji else float('nan'):+.2f}  "
                f"hyperext={100*np.mean([r['hyper'] for r in rs]):4.1f}%  "
                f"rot_jumps={sum(1 for r in rs if r['turn'] is not None and r['turn'] > 60)}  "
                f"pose_ok={pose_pct(rs)}  n={len(rs)}")
    def pose_pct(rs):
        lab = [r for r in rs if r["pose_ok"] is not None]
        return f"{100*np.mean([r['pose_ok'] for r in lab]):5.1f}%" if lab else "  -  "
    print("ALL  ", summary(rows))
    for lab in ("flat", "fist", "peace"):
        rs = [r for r in rows if r["pose"] == lab]
        if rs:
            fl = np.array([r["flex"] for r in rs])  # frames x 5 fingers x 3 joints
            print(f"  {lab:5s} pose_ok={pose_pct(rs)}  mean flexion (MCP/PIP/DIP) per finger: " + "  ".join(
                f"{n}:{fl[:, k, 0].mean():+.0f}/{fl[:, k, 1].mean():+.0f}/{fl[:, k, 2].mean():+.0f}"
                for k, n in enumerate(["T", "I", "M", "R", "P"])))
    if a.per_bin:
        for start in range(0, max(r["frame"] for r in rows) + 1, a.per_bin):
            rs = [r for r in rows if start <= r["frame"] < start + a.per_bin]
            if rs:
                print(f"{start:5d}", summary(rs))
    if a.dump:
        json.dump(rows, open(a.dump, "w"))


if __name__ == "__main__":
    main()
