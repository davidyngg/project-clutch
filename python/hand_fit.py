"""Fit a 3D hand model to MediaPipe's landmarks, one frame at a time.

MediaPipe gives two things per hand: image landmarks, whose x and y are
accurate, and "world" landmarks, a metric 3D guess whose shape is useful but
whose depth is biased (flat fingers come out bent by 20-30 degrees, and the
palm's tilt is often off). Neither alone poses a hand correctly, so this
module fits a jointed hand to both:

* The image is the main evidence. The model is projected into the camera
  (weak perspective: rotation, scale, 2D offset) and its joints are pulled
  onto the image landmarks. How short a bone looks in the image therefore
  sets how far it points toward or away from the camera.
* The world landmarks only settle what the image cannot: whether a bone that
  looks short points toward or away from the camera. They enter as a weak
  pull toward their joint directions and palm tilt.
* The model rules out impossible hands: the palm is rigid, fingers bend at
  the knuckle (two ways) and at two hinges, all within real joint ranges,
  the thumb curls in one plane, and bones keep the user's proportions.
* A weak pull toward the previous frame keeps the fit steady.

Two ways to use it (udp_sender.py --fit):

* hybrid (the default there): fit(..., palm_rot=...) takes the palm's
  rotation from MediaPipe's own 3D hand (image x, y and its image depth),
  which is steady through turns of the wrist, and fits only the fingers and
  thumb to the image. MediaPipe's image depth is their depth guide
  (DEPTH_GUIDE_WEIGHT) in place of the world landmarks.
* model: fit() also fits the palm's rotation to the image (below).

The palm is fitted first (rotation, scale, offset), then each finger and the
thumb on their own, which keeps every solve small and fast (a few ms per
hand). Fingers are fitted to where their joints sit relative to their own
knuckle in the image, so a palm shape that differs from the user's cannot
bend them.

Output points are in camera axes (x right, y down, z away from the camera),
wrist at the origin, in units of palm length (wrist to middle knuckle).

Proportions start from an average hand, grow when the camera sees a bone
longer than the model has it (a bone never looks longer than it is), and can
be captured from a flat hand with calibrate().
"""

from __future__ import annotations

import collections
import math

import numpy as np
from scipy.optimize import least_squares

PALM = (0, 5, 9, 13, 17)
FINGERS = ((5, 6, 7, 8), (9, 10, 11, 12), (13, 14, 15, 16), (17, 18, 19, 20))
# The thumb starts at the wrist: its base (MediaPipe's CMC joint) moves with
# the thumb, not with the palm.
THUMB = (0, 1, 2, 3, 4)
# Bones after the palm, in order: the thumb's 4, then each finger's 3.
SEGMENTS = tuple((THUMB[k], THUMB[k + 1]) for k in range(4)) + tuple(
    (f[k], f[k + 1]) for f in FINGERS for k in range(3))

# Average adult hand, flat, in palm lengths (wrist -> middle knuckle). Palm
# points are (across toward the index side, along toward the fingers) in the
# order of PALM; lengths follow SEGMENTS.
DEFAULT_PALM = np.array([
    [0.00, 0.00], [0.30, 0.95], [0.00, 1.00], [-0.22, 0.93], [-0.42, 0.82],
])
DEFAULT_LENGTHS = np.array([
    0.35, 0.48, 0.38, 0.33,
    0.47, 0.27, 0.23,
    0.52, 0.31, 0.25,
    0.48, 0.30, 0.24,
    0.38, 0.22, 0.21,
])

# Joint ranges in degrees. Knuckle: bend toward the palm and sideways spread
# (positive toward the thumb) around each finger's rest direction. Middle and
# end joints: bend only.
FINGER_RANGES = ((-30.0, 30.0), (-35.0, 100.0), (-8.0, 115.0), (-15.0, 95.0))
# Thumb bones (wrist -> base, base -> knuckle, knuckle -> middle joint,
# middle joint -> tip): (azimuth, elevation) ranges, absolute in palm axes;
# azimuth from the palm's along axis toward the index side, elevation toward
# the palm side. The last bones must be able to point across the palm (far
# negative azimuth) for the thumb to reach the ring and little fingers.
THUMB_RANGES = (((-10.0, 90.0), (-60.0, 90.0)),
                ((-60.0, 110.0), (-60.0, 90.0)),
                ((-160.0, 110.0), (-60.0, 90.0)),
                ((-160.0, 110.0), (-60.0, 90.0)))
# Rest spread of each finger (degrees, toward the thumb), measured from the
# palm's along axis: fingers fan out slightly.
REST_SPREAD = (8.0, 0.0, -8.0, -16.0)

# Residual weights. Image residuals are in palm lengths; the others are per
# radian (or per unit of direction difference, about a radian).
WORLD_WEIGHT = 0.12       # pull toward MediaPipe's 3D joint directions
# Pull of the fingers toward MediaPipe's own 3D hand (its image depth) when
# the palm's rotation comes from it (fit(palm_rot=...)). That depth is
# steadier than the world landmarks, so it counts for more.
DEPTH_GUIDE_WEIGHT = 0.6
# fit(palm_rot=...) lets the image fine-tune MediaPipe's palm rotation: at
# most REFINE_MAX_DEG degrees, pulled toward MediaPipe's rotation with
# REFINE_WEIGHT (per radian) and toward the last frame's correction with
# REFINE_TEMPORAL_WEIGHT; it changes by at most REFINE_MAX_STEP_DEG per
# frame, so a fast turn can't make it jump. Only once the user's palm shape
# is known (a flat hand was seen, or K), since the fit compares the image
# with that shape.
REFINE_MAX_DEG = 15.0
REFINE_WEIGHT = 0.1
REFINE_TEMPORAL_WEIGHT = 0.1
REFINE_MAX_STEP_DEG = 3.0
REFINE_NEEDS_CALIBRATION = True
# A real thumb bends at its middle and end joints about near-parallel
# axes: one curl, never a zig-zag or a sideways kink.
THUMB_PLANE_WEIGHT = 1.0
WORLD_ROT_WEIGHT = 0.05   # pull of the palm toward MediaPipe's 3D tilt
# Share of MediaPipe's image depth (normalized z) in that pull and in picking
# the palm's tilt; the world landmarks have the rest.
DEPTH_CUE_SHARE = 0.6
# Pinch: a thumb tip within CONTACT_IMAGE_GAP palm lengths of a fingertip in
# the image is pulled onto it (in 3D), with up to CONTACT_WEIGHT.
CONTACT_IMAGE_GAP = 0.2
CONTACT_WEIGHT = 6.0
# A chain is fitted from the last frame's answer and from MediaPipe's own
# guess; when the first fit lands within this (radians, every joint) of the
# second start, that start is skipped.
SAME_START = 0.35
LIMIT_WEIGHT = 4.0        # outside a joint range
TEMPORAL_WEIGHT = 0.04    # change since the last frame (palm)
# Change of the finger joints from the expected angles (per radian). This
# smooths the fingers inside the fit rather than only in the sender's
# filter afterward: at the same fingertip error that gives about 20% less
# finger jitter than a heavier filter.
CHAIN_TEMPORAL_WEIGHT = 0.5
# The expected joint angles: the last frame's, moved on by CHAIN_MOMENTUM of
# the last frame's change (0: penalize any change; 1: penalize only
# acceleration, as in UmeTrack's temporal loss). Measured on the test video
# and a recorded session, momentum added jitter without making the fingers
# more accurate, so it is off.
CHAIN_MOMENTUM = 0.0
# Proportions: a bone seen longer than its length grows toward that length.
LENGTH_GROWTH = 0.05
MAX_LENGTH_GROWTH = 1.3
# Proportions are also measured automatically whenever the hand is seen flat
# with straight fingers and the palm square to the camera, once there are
# AUTO_MIN_SAMPLES such frames (of the last AUTO_SAMPLES). A tilted hand looks
# shorter, never longer, so a frame only counts when the fitted palm is within
# AUTO_MAX_TILT_DEG of square-on, MediaPipe's image depth puts it within
# AUTO_MAX_DEPTH_TILT_DEG, its fingers within AUTO_MAX_FINGER_DEPTH (depth
# change over length) of the palm's plane, and the palm looks at least
# AUTO_MIN_AREA of the largest it has lately (AUTO_AREA_MEMORY per frame).
# The palm shape is the median of the last AUTO_SAMPLES samples. A finger
# bent only at its knuckle still looks straight, just shorter, so bone lengths
# are a high percentile (AUTO_LENGTH_PERCENTILE) of the last
# AUTO_LENGTH_SAMPLES samples: close to the longest each bone has looked.
AUTO_MAX_TILT_DEG = 40.0
AUTO_MAX_DEPTH_TILT_DEG = 22.0
AUTO_MAX_FINGER_DEPTH = 0.35
AUTO_MIN_AREA = 0.92
AUTO_AREA_MEMORY = 0.995
AUTO_LENGTH_PERCENTILE = 90
AUTO_LENGTH_SAMPLES = 600
AUTO_SAMPLES = 45
AUTO_MIN_SAMPLES = 8
# Choosing between the two palm tilts the image cannot tell apart: closer
# than FREE_SWITCH_DEG the better fit wins; farther, the other tilt must
# cost less than SWITCH_RATIO times the current one's (and by at least
# SWITCH_MIN_GAP) for SWITCH_MS in a row.
FREE_SWITCH_DEG = 30.0
# How sharply the blend between close tilts follows their fit (log cost ratio).
BLEND_SOFTNESS = 0.5
# How much the depth cue's palm facing (per radian squared) counts there.
TILT_DECIDE_WEIGHT = 0.01
SWITCH_RATIO = 0.6
SWITCH_MIN_GAP = 1e-4
SWITCH_MS = 90.0
# Sooner when the depth cue clearly agrees with the other tilt (within
# STRONG_AGREE_DEG of it) and not with the current one (beyond
# STRONG_DISAGREE_DEG): fast turns otherwise end in a half-turn jump.
STRONG_AGREE_DEG = 45.0
STRONG_DISAGREE_DEG = 90.0
STRONG_SWITCH_MS = 30.0
# Nearly opposite tilts (hand edge-on): a real turn never jumps between
# them, so wait longer for the evidence there.
FAR_SWITCH_DEG = 120.0
FAR_SWITCH_MS = 200.0
# Forget the last frame after this long without the hand.
RESET_MS = 300.0


def _unit(v):
    n = np.linalg.norm(v, axis=-1, keepdims=True)
    return v / np.maximum(n, 1e-9)


def rotation_matrix(rotvec) -> np.ndarray:
    """Rodrigues: rotation vector (axis * angle) -> 3 x 3 matrix."""
    angle = math.sqrt(rotvec[0] ** 2 + rotvec[1] ** 2 + rotvec[2] ** 2)
    if angle < 1e-12:
        return np.eye(3)
    x, y, z = rotvec[0] / angle, rotvec[1] / angle, rotvec[2] / angle
    c, s = math.cos(angle), math.sin(angle)
    t = 1.0 - c
    return np.array([
        [t * x * x + c, t * x * y - s * z, t * x * z + s * y],
        [t * x * y + s * z, t * y * y + c, t * y * z - s * x],
        [t * x * z - s * y, t * y * z + s * x, t * z * z + c],
    ])


def rotation_vector(m: np.ndarray) -> np.ndarray:
    """3 x 3 rotation matrix -> rotation vector."""
    cos = max(-1.0, min(1.0, (m[0, 0] + m[1, 1] + m[2, 2] - 1.0) * 0.5))
    angle = math.acos(cos)
    v = np.array([m[2, 1] - m[1, 2], m[0, 2] - m[2, 0], m[1, 0] - m[0, 1]])
    if angle < 1e-6:
        return 0.5 * v
    if angle > math.pi - 1e-4:
        # Near 180 degrees: axis from the diagonal.
        axis = np.sqrt(np.maximum((np.diag(m) + 1.0) * 0.5, 0.0))
        k = int(np.argmax(axis))
        axis[(k + 1) % 3] = math.copysign(axis[(k + 1) % 3], m[k, (k + 1) % 3])
        axis[(k + 2) % 3] = math.copysign(axis[(k + 2) % 3], m[k, (k + 2) % 3])
        return _unit(axis) * angle
    return v * (angle / (2.0 * math.sin(angle)))


def palm_frame(points: np.ndarray) -> np.ndarray:
    """Columns: across (toward the index side), along (wrist -> average
    knuckle) and their cross product. Same construction as
    ManoHand.palm_axes(), so both ends agree on what the palm's axes are."""
    along = _unit(points[[5, 9, 13, 17]].mean(0) - points[0])
    across = points[5] - points[17]
    across = _unit(across - along * (across @ along))
    return np.column_stack([across, along, np.cross(across, along)])


def _palm_in_own_axes(palm2d: np.ndarray) -> np.ndarray:
    """Flat palm points (PALM order) in palm_frame() axes, wrist at the
    origin, unit palm length."""
    pts = np.zeros((21, 3))
    for i, j in enumerate(PALM):
        pts[j, :2] = palm2d[i]
    local = (pts - pts[0]) @ palm_frame(pts)
    local /= np.linalg.norm(local[9])
    return local[list(PALM)]


def _palm_area(img: np.ndarray) -> float:
    """Area of the palm outline (wrist and knuckles) in the image."""
    pts = img[[0, 5, 9, 13, 17]]
    x, y = pts[:, 0], pts[:, 1]
    return 0.5 * abs(float(x @ np.roll(y, -1) - y @ np.roll(x, -1)))


def _wrap(a):
    return (a + math.pi) % (2.0 * math.pi) - math.pi


class HandFitter:
    """Per-hand fitting state. Call fit() once per frame."""

    def __init__(self, is_right: bool):
        # Palm side of the hand along palm_frame()'s third axis: index x
        # pinky (both from the wrist) points out of the palm of a right hand
        # and out of the back of a left one.
        self.palm_side = np.array([0.0, 0.0, 1.0 if is_right else -1.0])
        self.palm = _palm_in_own_axes(DEFAULT_PALM)
        self.lengths = DEFAULT_LENGTHS.copy()
        self.base_lengths = DEFAULT_LENGTHS.copy()
        self.calibrated = False
        # Goes up whenever the measured hand (palm shape, bone lengths)
        # changes, so the sender knows when to save it (profile()).
        self.profile_version = 0
        # Loaded from a saved profile and not yet measured this session:
        # bones still grow (_grow_lengths), and the depth baseline
        # (reference_scale) is taken at this session's first flat hand or K.
        self._loaded_only = False
        # Fitted scale (pixels per palm length) when proportions were first
        # captured, as a baseline for how far the hand is from the camera.
        self.reference_scale = None
        self._capture_reference = False
        self.scale = None
        self._samples = collections.deque(maxlen=AUTO_SAMPLES)
        self._length_samples = collections.deque(maxlen=AUTO_LENGTH_SAMPLES)
        self._flat_area = 0.0
        self.palm_pose = None   # rotation vector, scale (pixels per palm length)
        # fit(palm_rot=...): how far (degrees) the image may turn MediaPipe's
        # palm rotation (0: not at all), and the last frame's correction.
        self.refine_deg = REFINE_MAX_DEG
        self._correction = None
        self._switch_since = None
        self.fingers = None     # 4 x (spread, bend, bend, bend)
        self.thumb = None       # 4 x (azimuth, elevation)
        self.last_ms = None
        # The frame before the last one (fingers, thumb, time), and the joint
        # angles expected this frame from those two.
        self._before = None
        self._expect_fingers = self._expect_thumb = None

    # -- model ---------------------------------------------------------------

    def _finger_points(self, f, q):
        """Finger f's joints after its knuckle, relative to the knuckle, in
        palm axes. q = (spread, bend, bend, bend) in radians."""
        rest = math.radians(REST_SPREAD[f]) + q[0]
        u = np.array([math.sin(rest), math.cos(rest), 0.0])
        n = self.palm_side
        total = 0.0
        pts = np.zeros((3, 3))
        p = np.zeros(3)
        for k in range(3):
            total += q[1 + k]
            p = p + self.lengths[4 + 3 * f + k] * (u * math.cos(total) + n * math.sin(total))
            pts[k] = p
        return pts

    def _thumb_points(self, q):
        """Thumb joints after its base, relative to the base, in palm axes.
        q = 4 x (azimuth, elevation) flattened."""
        n = self.palm_side
        pts = np.zeros((4, 3))
        p = np.zeros(3)
        for k in range(4):
            az, el = q[2 * k], q[2 * k + 1]
            d = np.array([math.sin(az) * math.cos(el), math.cos(az) * math.cos(el), 0.0]) + n * math.sin(el)
            p = p + self.lengths[k] * d
            pts[k] = p
        return pts

    def local_points(self) -> np.ndarray:
        """All 21 joints of the current fit in palm axes."""
        pts = np.zeros((21, 3))
        for i, j in enumerate(PALM):
            pts[j] = self.palm[i]
        pts[list(THUMB[1:])] = pts[THUMB[0]] + self._thumb_points(self.thumb)
        for f, joints in enumerate(FINGERS):
            pts[list(joints[1:])] = pts[joints[0]] + self._finger_points(f, self.fingers[f])
        return pts

    def _finger_angles(self, f, rel):
        """Finger f's parameters from its 3 joints relative to the knuckle."""
        n = self.palm_side
        d0 = _unit(rel[0])
        q = np.zeros(4)
        q[0] = _wrap(math.atan2(d0[0], d0[1]) - math.radians(REST_SPREAD[f]))
        prev, before = 0.0, np.zeros(3)
        for k in range(3):
            d = _unit(rel[k] - before)
            before = rel[k]
            total = math.atan2(d @ n, math.hypot(d[0], d[1]))
            q[1 + k] = total - prev
            prev = total
        return q

    def _thumb_angles(self, rel):
        n = self.palm_side
        q = np.zeros(8)
        before = np.zeros(3)
        for k in range(4):
            d = _unit(rel[k] - before)
            before = rel[k]
            q[2 * k] = math.atan2(d[0], d[1])
            q[2 * k + 1] = math.asin(max(-1.0, min(1.0, d @ n)))
        return q

    # -- fitting -------------------------------------------------------------

    def fit(self, img: np.ndarray, world: np.ndarray | None, timestamp_ms: float,
            depth: np.ndarray | None = None, palm_rot: np.ndarray | None = None) -> np.ndarray | None:
        """img: 21 x 2 image landmarks (pixels, x right, y down); world: 21 x 3
        MediaPipe world landmarks in the same axes (or None); depth: MediaPipe's
        per-landmark image depth (normalized z) in the same pixel units (or
        None). Returns 21 x 3 joints in camera axes, wrist at the origin, in
        palm lengths."""
        palm_px = float(np.linalg.norm(img[9] - img[0]))
        if not np.isfinite(img).all() or palm_px < 1.0:
            return None
        world_rot = world_local = None
        if world is not None and np.isfinite(world).all():
            world_rot = palm_frame(world)
            world_local = (world - world[0]) @ world_rot
            world_local /= max(np.linalg.norm(world_local[9]), 1e-9)
        recent = (self.last_ms is not None and 0.0 < timestamp_ms - self.last_ms <= RESET_MS)
        if not recent:
            self.palm_pose = self.fingers = self.thumb = None
            self._correction = None
            self._before = None
        self._expect(timestamp_ms)
        if palm_rot is not None:
            return self._fit_given_palm(img, palm_px, palm_rot, depth, timestamp_ms)
        if self.palm_pose is None and world_rot is None:
            return None

        # Which way the palm tilts: MediaPipe's image depth stays continuous
        # when the hand turns edge-on, where its world landmarks often flip
        # to the mirror-image tilt. Fall back to the world landmarks.
        tilt_prior = world_rot
        priors = [] if world_rot is None else [(world_rot, 1.0)]
        if depth is not None and np.isfinite(depth).all() and np.ptp(depth) > 1e-3 * palm_px:
            tilt_prior = palm_frame(np.column_stack([img, depth]))
            # Both cues count, the steadier image depth more: neither one
            # alone can turn the hand over while the other disagrees.
            priors = [(tilt_prior, DEPTH_CUE_SHARE)] + [(f, 1.0 - DEPTH_CUE_SHARE) for f, _ in priors]
            if len(priors) == 1:
                priors = [(tilt_prior, 1.0)]
        # A flat palm looks the same tilted either way about the line of
        # sight (seen edge-on: thumb side up or thumb side down), so fit both
        # tilts and pick one by the palm fit, the depth cue and continuity
        # (_choose()). The fingers' fit is no guide here: at edge-on they
        # can bend either way and often fit the wrong tilt better.
        options = [(cost, pose, off) for pose, cost, off in self._fit_palm(img, palm_px, tilt_prior, priors)]
        _, pose, _ = self._choose(options, timestamp_ms)
        rot = rotation_matrix(pose[:3])
        fingers, thumb, _ = self._fit_fingers(img, palm_px, rot, pose[3], world_local)
        self.palm_pose = pose
        rot, scale = rotation_matrix(pose[:3]), float(pose[3])
        self._remember(fingers, thumb)
        self.last_ms = timestamp_ms
        self.scale = scale
        if self._capture_reference:
            self.reference_scale = scale
            self._capture_reference = False
        has_depth = tilt_prior is not None and tilt_prior is not world_rot
        if (abs(rot[2, 2]) > math.cos(math.radians(AUTO_MAX_TILT_DEG))
                and (not has_depth or abs(tilt_prior[2, 2]) > math.cos(math.radians(AUTO_MAX_DEPTH_TILT_DEG)))):
            self._auto_calibrate(img, depth if has_depth else None)
        if not self.calibrated or self._loaded_only:
            self._grow_lengths(img, rot, scale)
        return self.local_points() @ rot.T

    def _expect(self, timestamp_ms):
        """This frame's expected finger and thumb angles: the last frame's,
        moved on by CHAIN_MOMENTUM of the change between the two frames
        before (scaled to this frame's time step)."""
        self._expect_fingers, self._expect_thumb = self.fingers, self.thumb
        if CHAIN_MOMENTUM <= 0.0 or self.fingers is None or self._before is None:
            return
        fingers, thumb, before_ms = self._before
        step, last_step = timestamp_ms - self.last_ms, self.last_ms - before_ms
        if not 0.0 < last_step <= RESET_MS or step <= 0.0:
            return
        k = CHAIN_MOMENTUM * min(step / last_step, 2.0)
        self._expect_fingers = self.fingers + k * (self.fingers - fingers)
        self._expect_thumb = self.thumb + k * (self.thumb - thumb)

    def _remember(self, fingers, thumb):
        if self.fingers is not None and self.last_ms is not None:
            self._before = (self.fingers, self.thumb, self.last_ms)
        else:
            self._before = None
        self.fingers, self.thumb = fingers, thumb

    def _fit_given_palm(self, img, palm_px, rot, depth, timestamp_ms):
        """fit() with the palm's rotation given (MediaPipe's own, from its
        image depth): only the fingers are fitted, to the image, with
        MediaPipe's 3D hand as their depth guide."""
        seen = img[list(PALM)]
        flat = self.palm @ rot[:2, :].T
        a, b = flat - flat.mean(0), seen - seen.mean(0)
        scale = float((a * b).sum() / max((a * a).sum(), 1e-9))
        if not np.isfinite(scale) or scale <= 0.0:
            return None
        given = rot
        if self.refine_deg > 0.0 and (self.calibrated or not REFINE_NEEDS_CALIBRATION):
            rot, scale = self._refine_palm(seen, palm_px, rot, scale)
        else:
            self._correction = None
        guide = None
        if depth is not None and np.isfinite(depth).all():
            pts = np.column_stack([img, depth])
            guide = (pts - pts[0]) @ rot
            guide /= max(np.linalg.norm(guide[9]), 1e-9)
        fingers, thumb, _ = self._fit_fingers(img, palm_px, rot, scale, guide, DEPTH_GUIDE_WEIGHT)
        self.palm_pose = np.r_[rotation_vector(rot), scale]
        self._remember(fingers, thumb)
        self.last_ms = timestamp_ms
        self.scale = scale
        if self._capture_reference:
            self.reference_scale = scale
            self._capture_reference = False
        # Whether the hand lies flat. Until this session has measured a hand
        # loaded from a saved profile, by MediaPipe's own tilt: the fine-tune
        # (on for a loaded hand) would otherwise keep a flat hand from
        # counting. After that, by the fine-tuned tilt, which re-measures
        # less often and so keeps the palm steadier.
        flat_rot = given if self._loaded_only else rot
        if abs(flat_rot[2, 2]) > math.cos(math.radians(AUTO_MAX_DEPTH_TILT_DEG)):
            self._auto_calibrate(img, depth)
        if not self.calibrated or self._loaded_only:
            self._grow_lengths(img, rot, scale)
        return self.local_points() @ rot.T

    def _refine_palm(self, seen, palm_px, rot, scale):
        """Nudge MediaPipe's palm rotation so the palm (at the user's own
        shape) lines up with the image: MediaPipe's depth often has the tilt
        roughly right but not exactly. Pulled toward MediaPipe's rotation
        and the last frame's correction, and never more than refine_deg
        away from MediaPipe's rotation, so it cannot flip or snap."""
        prev = self._correction

        def residuals(x):
            r = rotation_matrix(x[:3]) @ rot
            proj = x[3] * (self.palm @ r[:2, :].T)
            proj += (seen - proj).mean(0)
            res = [((proj - seen) / palm_px).ravel(), REFINE_WEIGHT * x[:3]]
            if prev is not None:
                res.append(REFINE_TEMPORAL_WEIGHT * (x[:3] - prev))
            return np.concatenate(res)

        start = np.r_[np.zeros(3) if prev is None else prev, scale]
        sol = least_squares(residuals, start, method="lm", max_nfev=50)
        correction, new_scale = sol.x[:3].copy(), float(sol.x[3])
        clamped = False
        if prev is not None and REFINE_MAX_STEP_DEG > 0.0:
            step = correction - prev
            size = float(np.linalg.norm(step))
            if size > math.radians(REFINE_MAX_STEP_DEG):
                correction = prev + step * (math.radians(REFINE_MAX_STEP_DEG) / size)
                clamped = True
        angle = float(np.linalg.norm(correction))
        limit = math.radians(self.refine_deg)
        if angle > limit:
            correction = correction * (limit / angle)
            clamped = True
        refined = rotation_matrix(correction) @ rot
        if clamped:
            # Best size for the rotation actually used.
            model = self.palm @ refined[:2, :].T
            model = model - model.mean(0)
            denom = float(np.sum(model * model))
            if denom > 1e-12:
                new_scale = float(np.sum(model * (seen - seen.mean(0)))) / denom
        if not np.isfinite(new_scale) or new_scale <= 0.0:
            new_scale = scale
        self._correction = correction
        return refined, new_scale

    def _fit_fingers(self, img, palm_px, rot, scale, world_local, guide_weight=WORLD_WEIGHT):
        """Finger and thumb parameters for a given palm pose, and their total
        fitting cost."""
        to_image = rot[:2, :] * scale / palm_px
        fingers = np.zeros((4, 4))
        total = 0.0
        finger_priors = []
        for f, joints in enumerate(FINGERS):
            seen = (img[list(joints[1:])] - img[joints[0]]) / palm_px
            world_q = world_dirs = None
            if world_local is not None:
                rel = world_local[list(joints[1:])] - world_local[joints[0]]
                world_q = self._finger_angles(f, rel)
                world_dirs = _unit(np.diff(np.vstack([np.zeros(3), rel]), axis=0))
            finger_priors.append((seen, world_q, world_dirs))
            fingers[f], cost = self._fit_chain(
                lambda q, f=f: self._finger_points(f, q), seen, to_image,
                None if self._expect_fingers is None else self._expect_fingers[f], world_q,
                FINGER_RANGES, world_dirs, guide_weight=guide_weight)
            total += cost
        seen = (img[list(THUMB[1:])] - img[THUMB[0]]) / palm_px
        world_q = world_dirs = None
        if world_local is not None:
            rel = world_local[list(THUMB[1:])] - world_local[THUMB[0]]
            world_q = self._thumb_angles(rel)
            world_dirs = _unit(np.diff(np.vstack([np.zeros(3), rel]), axis=0))
        ranges = [r for bone in THUMB_RANGES for r in bone]
        thumb, cost = self._fit_chain(self._thumb_points, seen, to_image, self._expect_thumb, world_q,
                                      ranges, world_dirs, guide_weight=guide_weight, thumb=True)
        # Pinching: where the thumb tip meets a fingertip in the image, it
        # most likely touches it, so pull the thumb tip onto that fingertip.
        # Without this, small depth errors leave a visible gap between
        # pinching fingers.
        gaps = [np.linalg.norm(img[THUMB[4]] - img[joints[3]]) / palm_px for joints in FINGERS]
        f = int(np.argmin(gaps))
        if gaps[f] < CONTACT_IMAGE_GAP:
            weight = CONTACT_WEIGHT * (1.0 - gaps[f] / CONTACT_IMAGE_GAP)
            tip = self.palm[1 + f] + self._finger_points(f, fingers[f])[2]
            # In 3D: the image shows them touching, but the model's
            # proportions never match the image exactly, so a pull along the
            # line of sight alone leaves a gap.
            thumb, cost = self._fit_chain(
                self._thumb_points, seen, to_image, self._expect_thumb, None, ranges, world_dirs,
                extra=lambda q: weight * (self._thumb_points(q)[3] - tip),
                starts=[thumb, -thumb * np.array([0.0, 1.0] * 4) + thumb * np.array([1.0, 0.0] * 4)],
                guide_weight=guide_weight, thumb=True)
            # The finger may be the one bent the wrong way in depth: let it
            # meet the thumb too.
            base = self.palm[1 + f]
            thumb_tip = self._thumb_points(thumb)[3]
            seen_f, _, dirs_f = finger_priors[f]
            fingers[f], _ = self._fit_chain(
                lambda q: self._finger_points(f, q), seen_f, to_image,
                None if self._expect_fingers is None else self._expect_fingers[f], None, FINGER_RANGES, dirs_f,
                extra=lambda q: weight * (base + self._finger_points(f, q)[2] - thumb_tip),
                starts=[fingers[f]], guide_weight=guide_weight)
        return fingers, thumb, total + cost

    def _fit_palm(self, img, palm_px, tilt_prior, priors):
        """The rigid palm's pose (rotation vector camera <- palm axes, scale in
        pixels per palm length) and fitting cost, for each of the two tilts
        the image cannot tell apart: first the one that continues from the
        last frame (or that the depth cue suggests), then its mirror.
        priors: MediaPipe's palm tilts as [(palm axes, share)], shares
        summing to 1."""
        seen = img[list(PALM)]
        prev = self.palm_pose
        prev_rot = None if prev is None else rotation_matrix(prev[:3])

        def residuals(x):
            rot = rotation_matrix(x[:3])
            proj = x[3] * (self.palm @ rot[:2, :].T)
            proj += (seen - proj).mean(0)  # best 2D offset
            res = [((proj - seen) / palm_px).ravel()]
            for frame, share in priors:
                res.append(WORLD_ROT_WEIGHT * math.sqrt(share) * rotation_vector(frame.T @ rot))
            if prev_rot is not None:
                res.append(TEMPORAL_WEIGHT * rotation_vector(prev_rot.T @ rot))
            return np.concatenate(res)

        if prev is not None:
            start = prev.copy()
        else:
            flat = self.palm @ tilt_prior[:2, :].T
            span = np.linalg.norm(seen - seen.mean(0)) / max(np.linalg.norm(flat - flat.mean(0)), 1e-6)
            start = np.r_[rotation_vector(tilt_prior), span]
        first = least_squares(residuals, start, method="lm", max_nfev=100)
        flip = np.diag([1.0, 1.0, -1.0])
        mirror = np.r_[rotation_vector(flip @ rotation_matrix(first.x[:3]) @ flip), first.x[3]]
        second = least_squares(residuals, mirror, method="lm", max_nfev=100)

        # Judge each tilt without the pull toward the last frame, which
        # always favors staying on the current one.
        def judged(x):
            res = residuals(x)
            if prev_rot is not None:
                res = res[:-3]
            cost = 0.5 * float(res @ res)
            off = None
            if priors:
                # Which way the palm faces is what the two tilts disagree on:
                # how far is it from the facing MediaPipe's cues give?
                normal = rotation_matrix(x[:3])[:, 2]
                off2 = sum(share * math.acos(float(np.clip(normal @ frame[:, 2], -1.0, 1.0))) ** 2
                           for frame, share in priors)
                cost += TILT_DECIDE_WEIGHT * off2
                off = math.sqrt(off2)
            return cost, off
        return [(first.x, *judged(first.x)), (second.x, *judged(second.x))]

    def _choose(self, options, timestamp_ms):
        """Pick between the two palm tilts (see _fit_palm). Where they are
        close (palm facing the camera) they are blended by fit. Where
        they are farther apart, turning to the other one is a visible jump,
        so it must fit clearly better for SWITCH_MS first. Switching early,
        while the hand is still turning away from the camera, keeps that
        jump small."""
        keep, other = options
        turn = np.linalg.norm(rotation_vector(
            rotation_matrix(keep[1][:3]).T @ rotation_matrix(other[1][:3])))
        if self.palm_pose is None or turn < math.radians(FREE_SWITCH_DEG):
            # Close together: blend them by how well each fits, so the hand
            # glides from one to the other instead of snapping. Toward
            # FREE_SWITCH_DEG the blend hardens into a choice.
            self._switch_since = None
            x = math.log((keep[0] + 1e-6) / (other[0] + 1e-6)) / BLEND_SOFTNESS
            w = 1.0 / (1.0 + math.exp(-max(-50.0, min(50.0, x))))
            hard = max(0.0, 2.0 * turn / math.radians(FREE_SWITCH_DEG) - 1.0)
            w += (round(w) - w) * hard
            rk = rotation_matrix(keep[1][:3])
            rot = rk @ rotation_matrix(w * rotation_vector(rk.T @ rotation_matrix(other[1][:3])))
            pose = np.r_[rotation_vector(rot), (1 - w) * keep[1][3] + w * other[1][3]]
            off = None if keep[2] is None else (1 - w) * keep[2] + w * other[2]
            return ((1 - w) * keep[0] + w * other[0], pose, off)
        if other[0] < SWITCH_RATIO * keep[0] and keep[0] - other[0] > SWITCH_MIN_GAP:
            if self._switch_since is None:
                self._switch_since = timestamp_ms
        else:
            self._switch_since = None
        wait = SWITCH_MS if turn < math.radians(FAR_SWITCH_DEG) else FAR_SWITCH_MS
        if (turn < math.radians(FAR_SWITCH_DEG) and keep[2] is not None and other[2] is not None
                and other[2] < math.radians(STRONG_AGREE_DEG) and keep[2] > math.radians(STRONG_DISAGREE_DEG)):
            wait = STRONG_SWITCH_MS  # the depth cue clearly says the other way
        if self._switch_since is not None and timestamp_ms - self._switch_since >= wait:
            self._switch_since = None
            return other
        return keep

    def _fit_chain(self, model, seen, to_image, prev, world_q, ranges, world_dirs, extra=None,
                   starts=None, guide_weight=WORLD_WEIGHT, thumb=False):
        """Joint parameters of one chain (finger or thumb). model(q) gives
        its joints relative to the base in palm axes; to_image projects palm
        axes to the image in palm lengths; seen are the image offsets from
        the base. world_q / world_dirs are MediaPipe's 3D guess. extra(q),
        if given, adds residuals."""
        lo = np.radians([r[0] for r in ranges])
        hi = np.radians([r[1] for r in ranges])

        def residuals(q):
            pts = model(q)
            res = [((pts @ to_image.T) - seen).ravel(),
                   LIMIT_WEIGHT * (np.minimum(0.0, q - lo) + np.maximum(0.0, q - hi))]
            if world_dirs is not None or thumb:
                dirs = _unit(np.diff(np.vstack([np.zeros(3), pts]), axis=0))
            if world_dirs is not None:
                res.append(guide_weight * (dirs - world_dirs).ravel())
            if thumb:
                # Middle and end bends in one plane, the same way round.
                first, second = np.cross(dirs[1], dirs[2]), np.cross(dirs[2], dirs[3])
                res.append(THUMB_PLANE_WEIGHT * np.array([
                    dirs[3] @ first, min(0.0, float(first @ second))]))
            if prev is not None:
                res.append(CHAIN_TEMPORAL_WEIGHT * (q - prev))
            if extra is not None:
                res.append(extra(q))
            return np.concatenate(res)

        if starts is None:
            starts = [s for s in (prev, world_q) if s is not None]
        if not starts:
            starts = [np.clip(np.zeros(len(ranges)), lo, hi)]
        best = None
        for x0 in starts:
            x0 = np.clip(x0, lo, hi)
            if best is not None and np.max(np.abs(x0 - best.x)) < SAME_START:
                continue  # would only find the same answer again
            sol = least_squares(residuals, x0, method="lm", max_nfev=100)
            if best is None or sol.cost < best.cost:
                best = sol
        return best.x, best.cost

    def _grow_lengths(self, img, rot, scale):
        """A bone never looks longer than it is: grow any bone the camera
        sees longer than the model's length, up to a cap."""
        for k, (a, b) in enumerate(SEGMENTS):
            seen = np.linalg.norm(img[b] - img[a]) / scale
            if seen > self.lengths[k]:
                cap = MAX_LENGTH_GROWTH * self.base_lengths[k]
                self.lengths[k] = min(cap, self.lengths[k] + LENGTH_GROWTH * (seen - self.lengths[k]))

    def _auto_calibrate(self, img, depth=None):
        palm, lengths = self._measure_flat(img, depth)
        if palm is None:
            return
        # The palm looks biggest when it is square to the camera.
        area = _palm_area(img)
        self._flat_area = max(area, self._flat_area * AUTO_AREA_MEMORY)
        if area < AUTO_MIN_AREA * self._flat_area:
            return
        self._samples.append(palm)
        self._length_samples.append(lengths)
        if len(self._samples) < AUTO_MIN_SAMPLES:
            return
        self.palm = _palm_in_own_axes(np.median(self._samples, axis=0))
        seen = np.array(self._length_samples)
        enough = np.sum(np.isfinite(seen), axis=0) >= AUTO_MIN_SAMPLES
        if enough.any():
            measured = np.nanpercentile(seen[:, enough], AUTO_LENGTH_PERCENTILE, axis=0)
            self.lengths[enough] = measured
            self.base_lengths[enough] = measured
        # The thumb rarely lies flat; never let it shrink much.
        self.lengths[:4] = np.maximum(self.lengths[:4], 0.85 * DEFAULT_LENGTHS[:4])
        if not self.calibrated or self._loaded_only:
            self._capture_reference = True
            self._loaded_only = False
        self.calibrated = True
        self.profile_version += 1

    def calibrate(self, img: np.ndarray, depth: np.ndarray | None = None) -> str | None:
        """Capture palm shape and bone lengths from a flat hand with straight
        fingers, seen square-on, right now (the tracker's K). Returns None on
        success, otherwise why it was refused."""
        palm, lengths = self._measure_flat(img, depth)
        if palm is None:
            return "hand not found"
        if not np.isfinite(lengths[4:]).all():
            return "fingers not straight and flat"
        self.palm = _palm_in_own_axes(palm)
        thumb = np.where(np.isfinite(lengths[:4]), lengths[:4], self.lengths[:4])
        self.lengths = np.r_[np.maximum(thumb, 0.85 * DEFAULT_LENGTHS[:4]), lengths[4:]]
        self.base_lengths = self.lengths.copy()
        self.calibrated = True
        self._capture_reference = True
        self._loaded_only = False
        self.profile_version += 1
        # Later flat frames refine this one.
        self._samples.clear()
        self._length_samples.clear()
        return None

    def profile(self) -> dict | None:
        """The measured hand (palm shape and bone lengths, in palm lengths)
        for saving, or None while it has not been measured."""
        if not self.calibrated:
            return None
        return {"palm": np.round(self.palm, 5).tolist(),
                "lengths": np.round(self.lengths, 5).tolist(),
                "base_lengths": np.round(self.base_lengths, 5).tolist()}

    def load_profile(self, data: dict) -> str | None:
        """Start from a hand measured in an earlier session (profile()).
        Flat-hand frames and K still re-measure it. Returns None on success,
        otherwise why it was not used."""
        try:
            palm = np.array(data["palm"], dtype=float)
            lengths = np.array(data["lengths"], dtype=float)
            base = np.array(data.get("base_lengths", data["lengths"]), dtype=float)
        except (KeyError, TypeError, ValueError):
            return "not a saved hand"
        if (palm.shape != self.palm.shape or lengths.shape != DEFAULT_LENGTHS.shape
                or base.shape != DEFAULT_LENGTHS.shape):
            return "wrong shape"
        if not (np.isfinite(palm).all() and np.isfinite(lengths).all() and np.isfinite(base).all()):
            return "not finite"
        sane = (0.5 * DEFAULT_LENGTHS, 2.0 * DEFAULT_LENGTHS)
        if (np.any(lengths < sane[0]) or np.any(lengths > sane[1]) or np.any(base < sane[0])
                or np.any(base > sane[1]) or abs(np.linalg.norm(palm[2]) - 1.0) > 0.05
                or np.abs(palm).max() > 2.0):
            return "values out of range"
        self.palm, self.lengths, self.base_lengths = palm, lengths, base
        self.calibrated = True
        self._loaded_only = True
        self._samples.clear()
        self._length_samples.clear()
        return None

    def _measure_flat(self, img: np.ndarray, depth: np.ndarray | None = None):
        """Palm points and bone lengths of a hand seen square-on (palm length
        units), or (None, None) if there is no hand. A bone's length is NaN
        when its finger is not straight, or (from depth, MediaPipe's image
        depth in pixels, if given) points toward or away from the camera: it
        would look shorter than it is."""
        wrist = img[0]
        along = img[[5, 9, 13, 17]].mean(0) - wrist
        if np.linalg.norm(along) < 1.0:
            return None, None
        along = along / np.linalg.norm(along)
        across = np.array([along[1], -along[0]])
        if across @ (img[5] - img[17]) < 0:
            across = -across
        length = float(np.linalg.norm(img[9] - wrist))
        palm = np.array([[(img[j] - wrist) @ across, (img[j] - wrist) @ along] for j in PALM]) / length
        lengths = np.array([np.linalg.norm(img[b] - img[a]) for a, b in SEGMENTS]) / length

        def flat(a, b):
            return depth is None or abs(depth[b] - depth[a]) <= (
                AUTO_MAX_FINGER_DEPTH * np.linalg.norm(img[b] - img[a]))

        for f, joints in enumerate(FINGERS):
            segs = slice(4 + 3 * f, 7 + 3 * f)
            chord = np.linalg.norm(img[joints[3]] - img[joints[0]]) / length
            if (chord < 0.95 * lengths[segs].sum() or lengths[segs].sum() < 0.6 * DEFAULT_LENGTHS[segs].sum()
                    or not flat(joints[0], joints[3])):
                lengths[segs] = np.nan
        chord = np.linalg.norm(img[THUMB[4]] - img[THUMB[1]]) / length
        if depth is None or chord < 0.9 * lengths[1:4].sum() or not flat(THUMB[1], THUMB[4]):
            lengths[:4] = np.nan
        return palm, lengths
