"""Stream WiLoR hand tracking to Godot over UDP (experimental).

WiLoR (https://github.com/rolpotamias/WiLoR) finds hands with a YOLO
detector and fits a full 3D MANO hand to each one. This script sends the
same packets as udp_sender.py, so Godot needs no changes:

    {"hands": [{"handedness": "Left" | "Right",   # the user's own hand
                "position": [right, up, forward],
                "points": [[right, up, forward] * 21]}]}

Run it with the WiLoR environment (see TRACKING.md; the Godot dock runs it for you):

    addons/hand_tracking/runtime/wilor-venv/bin/python addons/hand_tracking/python/wilor_sender.py

--camera picks the camera like hand_tracking.py (auto prefers the
iPhone), --video PATH runs on a file instead, --view says where the camera
is (overhead or front, as in udp_sender.py). In the preview, K resets the
depth baseline (hold your hands at their resting height) and Q or Esc quits.

Speed: WiLoR's ViT runs on the Neural Engine (Core ML, converted on first
start), the rest of WiLoR on the CPU and the detector on the GPU, every
--detect-every frames alongside WiLoR; in between, each hand's box follows
WiLoR's own 2D keypoints. Camera frames are grabbed in a background thread
so the newest one is always the one processed, and the preview window never
holds up tracking.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import socket
import sys
import threading
import time
import types

import cv2
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

from udp_sender import HandSmoother, VIEWS, IMAGE_SCALE_X, IMAGE_SCALE_Y, DEPTH_SCALE  # noqa: E402
from camera_selection import ReadGrace, open_camera, resolve_camera  # noqa: E402
from udp_sender import RUNTIME_DIR  # noqa: E402
from control import control_port, listen  # noqa: E402

WILOR_DIR = RUNTIME_DIR / "WiLoR"

WINDOW_TITLE = "WiLoR hands - K: reset depth | Q: quit"
PREVIEW_WIDTH = 960
BASELINE_FRAMES = 30          # depth baseline: median over this many frames
RESCALE_FACTOR = 2.0          # WiLoR demo's box padding
TRACK_PAD = 1.24              # keypoint box -> detector-like box (measured median)
# Detector confidence (tools/test_movements.mov: real hands 0.72-0.92, false
# ones with no hand in view up to 0.39, a hand's second, wrong-label box up
# to 0.76, always on top of the real one). A tracked hand stays while the
# detector keeps finding it with DETECT_CONF; a new hand needs NEW_HAND_CONF
# on CONFIRM_RUNS detector runs in a row before it is sent.
DETECT_CONF = 0.25
NEW_HAND_CONF = 0.5
CONFIRM_RUNS = 2
CONFIRM_IOU = 0.3             # a detection this overlapped confirms a tracked hand
OVERLAP_IOU = 0.4            # two boxes this overlapped are the same hand
# WiLoR fits a hand to any crop; an output whose 2D keypoints do not look
# like a hand in its box is dropped (see plausible()). On the test video real
# hands keep every keypoint inside and span 0.58-1.04 of their box (0.73-0.91
# of a box that follows keypoints); crops with no hand often give 0.3-0.5.
MIN_INSIDE = 0.9              # share of keypoints inside the (padded) box
SIZE_RANGE = (0.5, 1.15)      # keypoint extent / box size
LOST_MS = 300                 # a hand unseen this long starts its smoothing afresh
# Pinch: a thumb tip within CONTACT_IMAGE_GAP palm lengths of a fingertip in
# WiLoR's 2D keypoints is pulled onto it in 3D (as in hand_fit.py), fully at
# CONTACT_FULL_GAP. WiLoR's depth often leaves the tips apart (ring and pinky
# by 0.4-0.7 palm lengths while touching in the image).
CONTACT_IMAGE_GAP = 0.2
CONTACT_FULL_GAP = 0.05
THUMB = [1, 2, 3, 4]
FINGERS = [[5, 6, 7, 8], [9, 10, 11, 12], [13, 14, 15, 16], [17, 18, 19, 20]]
BONES = [(0, 1), (1, 2), (2, 3), (3, 4), (0, 5), (5, 6), (6, 7), (7, 8), (0, 9), (9, 10), (10, 11),
         (11, 12), (0, 13), (13, 14), (14, 15), (15, 16), (0, 17), (17, 18), (18, 19), (19, 20)]


def _stub_renderers():
    """WiLoR's utils import pyrender (not installed, not needed): stand-ins."""
    for name in ("renderer", "mesh_renderer", "skeleton_renderer"):
        module = types.ModuleType(f"wilor.utils.{name}")
        for cls in ("Renderer", "MeshRenderer", "SkeletonRenderer"):
            setattr(module, cls, type(cls, (), {}))
        sys.modules[f"wilor.utils.{name}"] = module


COREML_DIR = WILOR_DIR / "coreml"


def coreml_backbone(backbone, skip_blocks: bool):
    """WiLoR's ViT transformer blocks as a Core ML model on the Neural Engine
    (about 1.5x the speed of torch on the GPU). They are converted once, on
    first use, and saved in runtime/WiLoR/coreml/. The patch embedding and the
    output layers stay in torch (with the embedding in the same Core ML
    model, the Neural Engine's result is wrong). Returns a torch module with
    the ViT's interface, or None if Core ML is unavailable."""
    try:
        import coremltools as ct
    except ImportError:
        return None
    import torch
    from wilor.utils.geometry import rot6d_to_rotmat
    path = COREML_DIR / ("vit_fast_b1.mlpackage" if skip_blocks else "vit_full_b1.mlpackage")
    joints = backbone.cfg.MANO.NUM_HAND_JOINTS + 1
    tokens = joints + 2 + 16 * 12
    blocks = [block for i, block in enumerate(backbone.blocks)
              if not (skip_blocks and i in backbone.blocks_to_skip[:5])]

    class Blocks(torch.nn.Module):
        def __init__(self):
            super().__init__()
            self.blocks, self.last_norm = torch.nn.ModuleList(blocks), backbone.last_norm

        def forward(self, x):
            for block in self.blocks:
                x = block(x)
            return self.last_norm(x)

    if not path.exists():
        print(f"Converting WiLoR's ViT to Core ML (once, about a minute) -> {path}", file=sys.stderr)
        backbone.float()
        with torch.no_grad():
            traced = torch.jit.trace(Blocks(), torch.zeros(1, tokens, backbone.embed_dim))
        mlmodel = ct.convert(traced, inputs=[ct.TensorType(name="x", shape=(1, tokens, backbone.embed_dim))],
                             outputs=[ct.TensorType(name="tokens")],
                             compute_precision=ct.precision.FLOAT16,
                             minimum_deployment_target=ct.target.macOS15, convert_to="mlprogram")
        COREML_DIR.mkdir(exist_ok=True)
        tmp = path.with_name(path.stem + ".tmp.mlpackage")
        mlmodel.save(str(tmp))
        tmp.rename(path)
    # Hands run one after the other: running a second hand on the GPU at the
    # same time was slower than waiting for the Neural Engine.
    engine = ct.models.MLModel(str(path), compute_units=ct.ComputeUnit.CPU_AND_NE)
    backbone.blocks = torch.nn.ModuleList()  # free the torch copy

    def run_blocks(inputs: np.ndarray) -> np.ndarray:
        return np.concatenate([engine.predict({"x": inputs[i:i + 1]})["tokens"]
                               for i in range(len(inputs))])

    class CoreMLViT(torch.nn.Module):
        """ViT.forward_features with the blocks on the Neural Engine."""

        def __init__(self):
            super().__init__()
            self.vit = backbone

        def train(self, mode=True):
            return torch.nn.Module.train(self, mode)

        def forward(self, x):
            vit, b = self.vit, x.shape[0]
            x, (hp, wp) = vit.patch_embed(x)
            x = x + vit.pos_embed[:, 1:] + vit.pos_embed[:, :1]
            pose = vit.pose_emb(vit.init_hand_pose.reshape(1, joints, vit.joint_rep_dim)).repeat(b, 1, 1)
            shape = vit.shape_emb(vit.init_betas).unsqueeze(1).repeat(b, 1, 1)
            cam = vit.cam_emb(vit.init_cam).unsqueeze(1).repeat(b, 1, 1)
            x = torch.cat([pose, shape, cam, x], 1)
            inputs = x.detach().float().cpu().numpy()
            x = torch.from_numpy(run_blocks(inputs)).to(x.device, x.dtype)
            pose = vit.decpose(x[:, :joints]).reshape(b, -1) + vit.init_hand_pose
            betas = vit.decshape(x[:, joints:joints + 1]).reshape(b, -1) + vit.init_betas
            cam = vit.deccam(x[:, joints + 1:joints + 2]).reshape(b, -1) + vit.init_cam
            feats = {"hand_pose": pose, "betas": betas, "cam": cam}
            rot = rot6d_to_rotmat(pose).view(b, joints, 3, 3)
            params = {"global_orient": rot[:, [0]], "hand_pose": rot[:, 1:], "betas": betas}
            img_feat = x[:, joints + 2:].reshape(b, hp, wp, -1).permute(0, 3, 1, 2)
            return params, cam, feats, img_feat

    return CoreMLViT()


class Wilor:
    """YOLO hand detector + WiLoR, one frame at a time."""

    def __init__(self, device: str = "auto", fp16: bool = True, skip_blocks: bool = False,
                 det_size: int = 640, coreml: bool = True):
        import torch
        sys.path.insert(0, str(WILOR_DIR))
        _stub_renderers()
        from wilor.configs import get_config
        from wilor.models.wilor import WiLoR
        from ultralytics import YOLO

        mps = torch.backends.mps.is_available()
        # The detector runs on the GPU; WiLoR's ViT on the Neural Engine
        # (Core ML) with the rest of WiLoR on the CPU, or all of it on the GPU.
        self.det_device = "mps" if mps and device in ("auto", "mps") else "cpu"
        if device == "auto":
            device = "cpu" if coreml and sys.platform == "darwin" else ("mps" if mps else "cpu")
        self.torch, self.device = torch, torch.device(device)
        cfg = get_config(str(WILOR_DIR / "pretrained_models" / "model_config.yaml"))
        cfg.defrost()
        cfg.MODEL.BBOX_SHAPE = [192, 256]
        cfg.MODEL.BACKBONE.pop("PRETRAINED_WEIGHTS", None)
        mano = WILOR_DIR / "mano_data"
        cfg.MANO.DATA_DIR = cfg.MANO.MODEL_PATH = str(mano)
        cfg.MANO.MEAN_PARAMS = str(mano / "mano_mean_params.npz")
        cfg.freeze()
        self.cfg = cfg
        model = WiLoR.load_from_checkpoint(
            str(WILOR_DIR / "pretrained_models" / "wilor_final.ckpt"),
            strict=False, cfg=cfg, init_renderer=False, map_location="cpu")
        model.eval()
        model.backbone.skip_blocks = skip_blocks
        self.backend = "torch"
        if coreml and sys.platform == "darwin":
            vit = coreml_backbone(model.backbone, skip_blocks)
            if vit is not None:
                model.backbone, self.backend = vit, "Core ML (Neural Engine)"
        fp16 = fp16 and device != "cpu"
        self.dtype = torch.float16 if fp16 else torch.float32
        if fp16:
            model = model.half()
        self.model = model.to(self.device)
        # The detector is a pickled ultralytics model (the official WiLoR
        # weights); torch >= 2.6 only loads it with weights_only=False.
        load = torch.load
        torch.load = lambda *a, **k: load(*a, **{**k, "weights_only": False})
        try:
            self.detector = YOLO(str(WILOR_DIR / "pretrained_models" / "detector.pt"))
        finally:
            torch.load = load
        self.det_size = det_size
        self.det_half = self.det_device != "cpu"
        self.mean = 255.0 * np.array(cfg.MODEL.IMAGE_MEAN, dtype=np.float32)
        self.std = 255.0 * np.array(cfg.MODEL.IMAGE_STD, dtype=np.float32)

    def detect(self, frame: np.ndarray) -> list[tuple[np.ndarray, bool, float]]:
        """(box x1 y1 x2 y2, is_right, confidence) per detected hand."""
        result = self.detector(frame, conf=DETECT_CONF, imgsz=self.det_size, half=self.det_half,
                               device=self.det_device, verbose=False)[0]
        data = result.boxes.data.cpu().numpy()
        return [(row[:4].astype(np.float32), bool(row[5] > 0.5), float(row[4])) for row in data]

    def _patch(self, frame: np.ndarray, box: np.ndarray, is_right: bool):
        """WiLoR's ViTDetDataset crop (anti-alias blur, flip for left hands),
        done on the box's region only."""
        size = 256
        center = (box[:2] + box[2:]) / 2.0
        w, h = RESCALE_FACTOR * (box[2:] - box[:2])
        # expand_to_aspect_ratio(.., [192, 256]).max()
        bbox_size = float(max(w * 256 / 192, h) if h / w < 256 / 192 else max(h, w))
        bbox_size = max(bbox_size, 8.0)
        height, width = frame.shape[:2]
        cx, cy = float(center[0]), float(center[1])
        # Region around the box (with blur margin), cropped before blurring.
        sigma = 0.0
        factor = bbox_size / size / 2.0
        if factor > 1.1:
            sigma = (factor - 1.0) / 2.0
        margin = int(np.ceil(4 * sigma)) + 2
        half = bbox_size / 2.0 + margin
        x0, y0 = max(int(cx - half), 0), max(int(cy - half), 0)
        x1, y1 = min(int(np.ceil(cx + half)) + 1, width), min(int(np.ceil(cy + half)) + 1, height)
        if x1 <= x0 or y1 <= y0:
            return None
        region = frame[y0:y1, x0:x1].astype(np.float32)
        if sigma > 0:
            ksize = 2 * int(np.ceil(4 * sigma)) + 1
            region = cv2.GaussianBlur(region, (ksize, ksize), sigma, borderType=cv2.BORDER_REFLECT)
        rx, ry = cx - x0, cy - y0
        if not is_right:
            region = region[:, ::-1]
            rx = region.shape[1] - rx - 1
        s = size / bbox_size
        trans = np.array([[s, 0, size / 2 - s * rx], [0, s, size / 2 - s * ry]], dtype=np.float32)
        patch = cv2.warpAffine(region, trans, (size, size), flags=cv2.INTER_LINEAR,
                               borderMode=cv2.BORDER_CONSTANT, borderValue=0)
        patch = (patch[:, :, ::-1] - self.mean) / self.std
        return patch.transpose(2, 0, 1), center, bbox_size

    def infer(self, frame: np.ndarray, hands: list[tuple[np.ndarray, bool, float]]) -> list[dict]:
        """WiLoR on each (box, is_right, conf): joints in camera axes (x right,
        y down, z away, meters, left hands un-flipped), camera translation and
        2D keypoints in pixels."""
        torch = self.torch
        items = [(self._patch(frame, box, right), right, conf, box) for box, right, conf in hands]
        items = [item for item in items if item[0] is not None]
        if not items:
            return []
        hands_box = [item[3] for item in items]
        items = [item[:3] for item in items]
        img = torch.from_numpy(np.stack([p[0] for p, _, _ in items])).to(self.device, self.dtype)
        right = np.array([r for _, r, _ in items], dtype=np.float32)
        with torch.no_grad():
            out = self.model({"img": img})
        cam = out["pred_cam"].float().cpu().numpy()
        joints = out["pred_keypoints_3d"].float().cpu().numpy()
        height, width = frame.shape[:2]
        focal = self.cfg.EXTRA.FOCAL_LENGTH / self.cfg.MODEL.IMAGE_SIZE * max(width, height)
        results = []
        for n, ((_, center, bbox_size), is_right, conf) in enumerate(items):
            sign = 2 * right[n] - 1
            j = joints[n].copy()
            j[:, 0] *= sign
            # cam_crop_to_full (demo.py), with pred_cam[1] flipped for left hands.
            bs = bbox_size * cam[n, 0] + 1e-9
            cam_t = np.array([2 * (center[0] - width / 2) / bs + sign * cam[n, 1],
                              2 * (center[1] - height / 2) / bs + cam[n, 2],
                              2 * focal / bs])
            p = j + cam_t
            kp2d = focal * p[:, :2] / p[:, 2:3] + np.array([width / 2, height / 2])
            results.append({"is_right": bool(is_right), "conf": conf, "joints": j,
                            "cam_t": cam_t, "kp2d": kp2d, "box": hands_box[n]})
        return results


def keypoint_box(kp2d: np.ndarray) -> np.ndarray:
    """A detector-sized box around 2D keypoints."""
    lo, hi = kp2d.min(0), kp2d.max(0)
    center, half = (lo + hi) / 2, (hi - lo) / 2 * TRACK_PAD
    return np.concatenate([center - half, center + half]).astype(np.float32)


def iou(a: np.ndarray, b: np.ndarray) -> float:
    w = max(0.0, min(a[2], b[2]) - max(a[0], b[0]))
    h = max(0.0, min(a[3], b[3]) - max(a[1], b[1]))
    inter = w * h
    union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - inter
    return inter / max(union, 1e-9)


def one_per_hand(hands: list[tuple]) -> list[tuple]:
    """At most one Left and one Right (the most confident), and no two boxes
    on the same hand (the detector sometimes reports a hand as both)."""
    best: dict[bool, tuple] = {}
    for hand in hands:
        if hand[1] not in best or hand[2] > best[hand[1]][2]:
            best[hand[1]] = hand
    kept = sorted(best.values(), key=lambda hand: -hand[2])
    if len(kept) == 2 and iou(kept[0][0], kept[1][0]) > OVERLAP_IOU:
        kept = kept[:1]
    return kept


def plausible(result: dict) -> bool:
    """Whether WiLoR's 2D keypoints look like a hand in the box it was given:
    mostly inside it and about its size. WiLoR outputs a hand for any crop, so
    a box on no hand (or one drifting off it) gives a hand of the wrong size
    or one sticking out of the box."""
    kp, box = result["kp2d"], result["box"]
    if not np.isfinite(kp).all():
        return False
    size = float(max(box[2] - box[0], box[3] - box[1], 1.0))
    pad = 0.15 * size
    inside = ((kp[:, 0] >= box[0] - pad) & (kp[:, 0] <= box[2] + pad) &
              (kp[:, 1] >= box[1] - pad) & (kp[:, 1] <= box[3] + pad)).mean()
    extent = float((kp.max(0) - kp.min(0)).max()) / size
    return inside >= MIN_INSIDE and SIZE_RANGE[0] <= extent <= SIZE_RANGE[1]


class HandTracker:
    """Each hand's box follows its last keypoints. Every few frames the
    detector runs (on the GPU, alongside WiLoR on the Neural Engine) on the
    same frame: a tracked hand it does not find again (a box of the same
    label overlapping it) is dropped at once, and a new hand is sent only
    after CONFIRM_RUNS detector runs in a row found it (the detector then
    runs every frame until it is confirmed or gone). With no hand tracked the
    detector runs on every frame. At most one Left and one Right. Outputs
    that do not look like a hand (plausible()) are dropped with their track.
    A hand that is lost gets no packet: nothing stale or extrapolated."""

    def __init__(self, wilor: Wilor, detect_every: int = 3, max_hands: int = 2, only: str = "any"):
        from concurrent.futures import ThreadPoolExecutor
        self.wilor, self.detect_every = wilor, max(1, detect_every)
        self.max_hands = max(1, min(2, max_hands))
        # Which hands may be tracked: is_right values.
        self.allowed = {"any": {False, True}, "left": {False}, "right": {True}}[only]
        self.tracks: dict[bool, np.ndarray] = {}  # is_right -> box
        self.candidates: dict[bool, tuple[np.ndarray, float, int]] = {}  # is_right -> box, conf, runs
        self.count = 0
        self.pool = ThreadPoolExecutor(1)

    def __call__(self, frame: np.ndarray, timestamp_ms: float) -> list[dict]:
        tracked = [(box, right, 1.0) for right, box in self.tracks.items()]
        run_detector = not tracked or bool(self.candidates) or self.count % self.detect_every == 0
        self.count += 1
        future = self.pool.submit(self.wilor.detect, frame) if run_detector else None
        results = self.wilor.infer(frame, tracked) if tracked else []
        results = [r for r in results if plausible(r)]
        if future is not None:
            detections = future.result()
            results = [r for r in results if self._confirmed(r, detections)]
            new = self._new_hands(detections, results)
            if new:
                results += [r for r in self.wilor.infer(frame, new) if plausible(r)]
        self.tracks = {r["is_right"]: keypoint_box(r["kp2d"]) for r in results}
        return results

    @staticmethod
    def _confirmed(result: dict, detections: list[tuple]) -> bool:
        box = keypoint_box(result["kp2d"])
        return any(right == result["is_right"] and iou(box, det) > CONFIRM_IOU
                   for det, right, _ in detections)

    def _new_hands(self, detections: list[tuple], results: list[dict]) -> list[tuple]:
        """Detections that are no tracked hand (by label or by place), each
        counted up as a candidate; returns those now confirmed."""
        taken = [keypoint_box(r["kp2d"]) for r in results]
        labels = {r["is_right"] for r in results}
        if len(results) >= self.max_hands:
            self.candidates = {}
            return []
        fresh = [d for d in detections if d[2] >= NEW_HAND_CONF and d[1] not in labels
                 and d[1] in self.allowed and all(iou(d[0], box) < OVERLAP_IOU for box in taken)]
        candidates, confirmed = {}, []
        for box, right, conf in one_per_hand(fresh):
            previous = self.candidates.get(right)
            runs = previous[2] + 1 if previous is not None and iou(previous[0], box) > CONFIRM_IOU else 1
            if runs >= CONFIRM_RUNS and len(results) + len(confirmed) < self.max_hands:
                confirmed.append((box, right, conf))
            else:
                candidates[right] = (box, conf, runs)
        self.candidates = candidates
        return confirmed


def hand_points(joints: np.ndarray) -> np.ndarray | None:
    """Wrist at the origin, in palm lengths (wrist -> middle knuckle), camera
    axes: the same as udp_sender.direct_points()."""
    pts = joints - joints[0]
    length = np.linalg.norm(pts[9])
    return None if length < 1e-6 or not np.isfinite(pts).all() else pts / length


def _reach(points: np.ndarray, target: np.ndarray, iterations: int = 6) -> np.ndarray:
    """Turn a chain (base first) at its joints so its tip moves toward
    target, keeping the base and every segment's length (cyclic coordinate
    descent)."""
    points = points.copy()
    for _ in range(iterations):
        for k in range(len(points) - 2, -1, -1):
            to_tip, to_target = points[-1] - points[k], target - points[k]
            a, b = np.linalg.norm(to_tip), np.linalg.norm(to_target)
            if a < 1e-9 or b < 1e-9:
                continue
            u, v = to_tip / a, to_target / b
            axis, cos = np.cross(u, v), float(np.clip(u @ v, -1.0, 1.0))
            sin = np.linalg.norm(axis)
            if sin < 1e-9:
                continue
            axis /= sin
            # Rodrigues: rotate everything past joint k about it.
            cross = np.array([[0, -axis[2], axis[1]], [axis[2], 0, -axis[0]], [-axis[1], axis[0], 0]])
            rot = np.eye(3) + sin * cross + (1 - cos) * cross @ cross
            points[k + 1:] = (points[k + 1:] - points[k]) @ rot.T + points[k]
    return points


def close_pinch(joints: np.ndarray, kp2d: np.ndarray) -> np.ndarray:
    """Where WiLoR's 2D keypoints show the thumb tip on a fingertip, pull the
    two together in 3D (see CONTACT_IMAGE_GAP): the thumb reaches for the
    fingertip, then the finger for the thumb tip, each by the contact
    weight. Any of the four fingers; joints in camera axes."""
    palm_px = float(np.linalg.norm(kp2d[9] - kp2d[0]))
    if palm_px < 1e-6:
        return joints
    gaps = [float(np.linalg.norm(kp2d[THUMB[-1]] - kp2d[f[-1]])) / palm_px for f in FINGERS]
    f = int(np.argmin(gaps))
    if gaps[f] >= CONTACT_IMAGE_GAP:
        return joints
    weight = float(np.clip((CONTACT_IMAGE_GAP - gaps[f]) / (CONTACT_IMAGE_GAP - CONTACT_FULL_GAP), 0.0, 1.0))
    weight = weight * weight * (3.0 - 2.0 * weight)
    out = joints.copy()
    thumb, finger = THUMB, FINGERS[f]
    out[thumb] = _reach(out[thumb], out[thumb[-1]] + weight * (out[finger[-1]] - out[thumb[-1]]))
    out[finger] = _reach(out[finger], out[finger[-1]] + weight * (out[thumb[-1]] - out[finger[-1]]))
    return out


class PacketMaker:
    """WiLoR results -> Godot packets, with udp_sender's smoothing."""

    def __init__(self, view: str = "overhead"):
        self.to_user = VIEWS[view]
        self.smoothers = {"Left": HandSmoother(), "Right": HandSmoother()}
        self.last_seen: dict[str, float] = {}
        self.depth_samples: dict[str, list[float]] = {}
        self.depth_ref: dict[str, float] = {}

    def reset_depth(self):
        self.depth_samples.clear()
        self.depth_ref.clear()

    def _depth(self, label: str, z: float) -> float:
        if label not in self.depth_ref:
            samples = self.depth_samples.setdefault(label, [])
            samples.append(z)
            if len(samples) < BASELINE_FRAMES:
                return 0.0
            self.depth_ref[label] = float(np.median(samples))
        return (z / self.depth_ref[label] - 1.0) * DEPTH_SCALE

    def __call__(self, results: list[dict], width: int, height: int, timestamp_ms: float) -> list[dict]:
        packets = []
        for r in results:
            # WiLoR's is_right is the real hand in an unmirrored image, which
            # is the user's own hand from any camera placement.
            label = "Right" if r["is_right"] else "Left"
            r["pulled"] = close_pinch(r["joints"], r["kp2d"])
            points = hand_points(r["pulled"])
            if points is None:
                continue
            wrist = r["kp2d"][0]
            position = self.to_user([
                (wrist[0] / width - 0.5) * IMAGE_SCALE_X,
                (wrist[1] / height - 0.5) * IMAGE_SCALE_Y,
                self._depth(label, float(r["cam_t"][2])),
            ])
            # A hand back after being lost starts afresh rather than
            # sliding over from where it was last seen.
            if timestamp_ms - self.last_seen.get(label, -1e9) > LOST_MS:
                self.smoothers[label] = HandSmoother()
            self.last_seen[label] = timestamp_ms
            points, position = self.smoothers[label](points, np.array(position, dtype=float), timestamp_ms)
            packets.append({
                "handedness": label,
                "position": [float(v) for v in position],
                "points": [[round(float(v), 5) for v in self.to_user(p)] for p in points],
            })
        return packets


class LatestFrame:
    """Grabs camera frames in a background thread; read() returns the newest."""

    def __init__(self, capture):
        self.capture, self.frame, self.stamp = capture, None, 0.0
        self.cond, self.running, self.seq = threading.Condition(), True, 0
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()

    def _run(self):
        grace = ReadGrace()
        while self.running:
            ok, frame = self.capture.read()
            if not ok and not grace.failed():
                time.sleep(0.03)  # an iPhone camera can pause while waking up
                continue
            if ok:
                grace.ok()
            with self.cond:
                if not ok:
                    self.running = False
                else:
                    self.frame, self.stamp = frame, time.monotonic() * 1000.0
                    self.seq += 1
                self.cond.notify_all()

    def read(self, last_seq: int):
        with self.cond:
            while self.running and self.seq == last_seq:
                self.cond.wait(1.0)
            if self.seq == last_seq:
                return None
            return self.seq, self.frame, self.stamp

    def stop(self):
        self.running = False
        self.thread.join(timeout=1.0)


def draw_preview(frame: np.ndarray, results: list[dict], fps: float) -> np.ndarray:
    scale = PREVIEW_WIDTH / frame.shape[1]
    view = cv2.resize(frame, (PREVIEW_WIDTH, int(frame.shape[0] * scale)))
    for r in results:
        color = (80, 200, 255) if r["is_right"] else (255, 160, 80)
        kp = (r["kp2d"] * scale).astype(int)
        for i, j in BONES:
            cv2.line(view, tuple(kp[i]), tuple(kp[j]), color, 2, cv2.LINE_AA)
        for p in kp:
            cv2.circle(view, tuple(p), 3, (255, 255, 255), -1, cv2.LINE_AA)
        cv2.putText(view, "Right" if r["is_right"] else "Left", tuple(kp[0] + [6, 18]),
                    cv2.FONT_HERSHEY_SIMPLEX, 0.6, color, 2, cv2.LINE_AA)
    cv2.putText(view, f"{fps:4.1f} fps   K: reset depth   Q: quit", (10, 24),
                cv2.FONT_HERSHEY_SIMPLEX, 0.6, (0, 255, 0), 2, cv2.LINE_AA)
    return view


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--camera", default="auto", help="auto (prefers the iPhone), iphone, a name or an index")
    parser.add_argument("--video", type=Path, help="run on a video file instead of a camera")
    parser.add_argument("--view", choices=sorted(VIEWS), default="overhead",
                        help="camera placement (default: overhead)")
    parser.add_argument("--host", default="127.0.0.1", help="Godot UDP host")
    parser.add_argument("--port", type=int, default=5005, help="Godot UDP port")
    parser.add_argument("--no-preview", action="store_true", help="no preview window")
    parser.add_argument("--rotate-180", action="store_true",
                        help="turn the camera image upside down before tracking (camera mounted the other way round)")
    parser.add_argument("--control-port", type=int, default=None,
                        help="UDP port for commands from Godot (default: --port + 1)")
    parser.add_argument("--device", default="auto",
                        help="torch device for WiLoR outside the Neural Engine: auto, mps or cpu")
    parser.add_argument("--no-coreml", action="store_true",
                        help="run WiLoR's ViT in torch (GPU) instead of on the Neural Engine")
    parser.add_argument("--fp32", action="store_true", help="full precision (slower)")
    parser.add_argument("--fast", action="store_true",
                        help="WiLoR's --fast: drop five of the ViT's 32 blocks (about 10%% faster, "
                             "slightly less accurate)")
    parser.add_argument("--detect-every", type=int, default=3,
                        help="run the hand detector every N frames (default: 3)")
    parser.add_argument("--detect-size", type=int, default=640, help="detector input size (default: 640)")
    parser.add_argument("--max-hands", type=int, choices=(1, 2), default=2,
                        help="track at most this many hands (1 is faster; default: 2)")
    parser.add_argument("--only-hand", choices=("any", "left", "right"), default="any",
                        help="track only this hand (default: any)")
    parser.add_argument("--dump", type=Path, help=argparse.SUPPRESS)
    parser.add_argument("--frames", type=Path, help=argparse.SUPPRESS)  # --video: only these frame_idx
    return parser.parse_args(argv)


def main(argv=None) -> int:
    args = parse_args(argv)
    print("Loading WiLoR...", file=sys.stderr)
    try:
        wilor = Wilor(args.device, fp16=not args.fp32, skip_blocks=args.fast,
                      det_size=args.detect_size, coreml=not args.no_coreml)
    except RuntimeError as error:
        if args.device != "auto":
            raise
        print(f"MPS failed ({error}); using the CPU.", file=sys.stderr)
        wilor = Wilor("cpu", fp16=False, skip_blocks=args.fast, det_size=args.detect_size,
                      coreml=not args.no_coreml)
    print(f"WiLoR: ViT on {wilor.backend if wilor.backend != 'torch' else wilor.device}, "
          f"rest on {wilor.device}, detector on {wilor.det_device}.", file=sys.stderr)
    tracker = HandTracker(wilor, args.detect_every, args.max_hands, args.only_hand)
    maker = PacketMaker(args.view)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    dump = args.dump.open("w", encoding="utf-8") if args.dump else None
    wanted = None
    if args.frames:
        wanted = {int(json.loads(line)["frame_idx"]) for line in args.frames.open(encoding="utf-8")}

    grabber = capture = None
    if args.video:
        capture = cv2.VideoCapture(str(args.video))
        video_fps = capture.get(cv2.CAP_PROP_FPS) or 30.0
    else:
        choice = resolve_camera(args.camera)
        print(f"Using camera {choice.index}: {choice.name}", file=sys.stderr)
        capture = open_camera(choice)
        if capture is None:
            raise SystemExit(f"Cannot open {choice.name}. Check camera permissions, or that the iPhone "
                             "is nearby, unlocked once and on the same Wi-Fi/Apple ID.")
        if choice.is_iphone:
            print("For the widest iPhone view: macOS Video menu > turn Center Stage off > "
                  "hover the preview > choose 0.5x.", file=sys.stderr)
    if not capture.isOpened():
        raise SystemExit(f"Cannot open {args.video or 'the camera'}. Check camera permissions.")
    if not args.video:
        grabber = LatestFrame(capture)
    if not args.no_preview:
        cv2.namedWindow(WINDOW_TITLE, cv2.WINDOW_NORMAL | cv2.WINDOW_KEEPRATIO)

    busy = []  # processing time of frames with hands
    stop, reset = threading.Event(), threading.Event()
    listen(args.control_port or control_port(args.port), lambda command: reset.set())
    shown = {"seq": 0, "view": None}  # newest result for the preview

    def track():
        """Grab, track and send, as fast as WiLoR goes (the preview window
        runs separately on the main thread so it never slows this down)."""
        frame_idx, seq, fps, last = -1, 0, 0.0, None
        while not stop.is_set():
            if grabber:
                got = grabber.read(seq)
                if got is None:
                    print("Camera stopped delivering frames.", file=sys.stderr)
                    break
                seq, frame, timestamp_ms = got
            else:
                ok, frame = capture.read()
                if not ok:
                    break
                frame_idx += 1
                if wanted is not None and frame_idx not in wanted:
                    continue
                timestamp_ms = frame_idx * 1000.0 / video_fps
            if args.rotate_180:
                frame = cv2.rotate(frame, cv2.ROTATE_180)
            if reset.is_set():
                reset.clear()
                maker.reset_depth()
                print("Depth baseline reset.", file=sys.stderr)
            height, width = frame.shape[:2]
            started = time.perf_counter()
            results = tracker(frame, timestamp_ms)
            packets = maker(results, width, height, timestamp_ms)
            if results:
                busy.append(time.perf_counter() - started)
            if packets:
                sock.sendto(json.dumps({"hands": packets}).encode("utf-8"), (args.host, args.port))
            if dump:
                dump.write(json.dumps({"frame_idx": frame_idx, "timestamp_ms": timestamp_ms,
                                       "hands": packets}) + "\n")
            now = time.perf_counter()
            if last is not None:
                rate = 1.0 / max(now - last, 1e-6)
                fps = 0.9 * fps + 0.1 * rate if fps else rate
            last = now
            shown["view"] = (frame, results, fps)
            shown["seq"] += 1
        stop.set()

    worker = threading.Thread(target=track, daemon=True)
    worker.start()
    try:
        seen = 0
        while worker.is_alive():
            if args.no_preview:
                worker.join(0.2)
                continue
            if shown["seq"] != seen and shown["view"] is not None:
                seen = shown["seq"]
                cv2.imshow(WINDOW_TITLE, draw_preview(*shown["view"]))
            key = cv2.waitKey(10) & 0xFF
            if key in (ord("q"), ord("Q"), 27):
                break
            if key in (ord("k"), ord("K")):
                reset.set()
    except KeyboardInterrupt:
        pass
    finally:
        stop.set()
        worker.join(5.0)
        if grabber:
            grabber.stop()
        capture.release()
        if dump:
            dump.close()
        sock.close()
        if not args.no_preview:
            cv2.destroyAllWindows()
    if busy:
        mean = float(np.mean(busy[min(10, len(busy) - 1):]))
        print(f"Tracking took {mean * 1000:.1f} ms per frame with hands ({1 / mean:.1f} fps).",
              file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
