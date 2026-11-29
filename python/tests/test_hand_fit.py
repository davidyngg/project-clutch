"""Synthetic checks for python/hand_fit.py: a hand posed with known joint
angles, seen by a camera from several angles, must be fitted back."""
import math
from pathlib import Path
import sys
import unittest

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from hand_fit import FINGERS, HandFitter, palm_frame, rotation_matrix  # noqa: E402


def posed_hand(is_right, fingers_deg, thumb_deg, rotvec):
    """Joints in camera axes for a hand made from HandFitter's own model."""
    h = HandFitter(is_right)
    h.fingers = np.radians(fingers_deg)
    h.thumb = np.radians(thumb_deg)
    return h.local_points() @ rotation_matrix(rotvec).T


class HandFitTest(unittest.TestCase):
    def check(self, is_right, fingers, thumb, rotvec):
        truth = posed_hand(is_right, fingers, thumb, rotvec)
        img = truth[:, :2] * 300.0 + np.array([600.0, 400.0])
        fitter = HandFitter(is_right)
        out = None
        for frame in range(5):  # world = truth, as if MediaPipe were exact
            out = fitter.fit(img, truth * 0.09, frame * 33.0)
        err = np.linalg.norm(out - (truth - truth[0]), axis=1).max()
        self.assertLess(err, 0.05, f"max joint error {err:.3f} palm lengths")

    def test_flat_palm_down(self):
        self.check(True, [[0, 0, 0, 0]] * 4, [40, 0, 30, 10, 20, 10, 10, 10], [math.pi, 0, 0])

    def test_fist_tilted(self):
        self.check(True, [[0, 80, 95, 60]] * 4, [50, 10, 40, 30, 30, 30, 20, 30], [2.6, 0.4, 0.3])

    def test_left_peace_sign(self):
        fingers = [[8, 5, 0, 0], [-8, 5, 0, 0], [0, 85, 95, 60], [0, 85, 95, 60]]
        self.check(False, fingers, [50, 10, 50, 40, 40, 40, 30, 40], [0.3, 2.8, 0.2])

    def test_finger_toward_camera(self):
        fingers = [[0, 70, 10, 5], [0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0]]
        self.check(True, fingers, [40, 0, 30, 10, 20, 10, 10, 10], [math.pi, 0.2, 0])


class HybridFitTest(unittest.TestCase):
    """fit(palm_rot=...): the palm's rotation from MediaPipe's own 3D hand,
    fingers fitted to the image with its depth as a guide."""

    def run_fit(self, is_right, fingers, thumb, rotvec, depth_noise=0.0):
        truth = posed_hand(is_right, fingers, thumb, rotvec)
        img = truth[:, :2] * 300.0 + np.array([600.0, 400.0])
        rng = np.random.default_rng(1)
        fitter = HandFitter(is_right)
        out = None
        for frame in range(5):
            depth = truth[:, 2] * 300.0 + rng.normal(0.0, depth_noise * 300.0, 21) * (np.arange(21) > 4)
            direct = np.column_stack([img, depth])
            out = fitter.fit(img, None, frame * 33.0, depth, palm_rot=palm_frame(direct))
        return truth - truth[0], out

    def test_poses(self):
        for args in ((True, [[0, 80, 95, 60]] * 4, [50, 10, 40, 30, 30, 30, 20, 30], [2.6, 0.4, 0.3]),
                     (False, [[8, 5, 0, 0], [-8, 5, 0, 0], [0, 85, 95, 60], [0, 85, 95, 60]],
                      [50, 10, 50, 40, 40, 40, 30, 40], [0.3, 2.8, 0.2])):
            truth, out = self.run_fit(*args)
            err = np.linalg.norm(out - truth, axis=1).max()
            self.assertLess(err, 0.08, f"max joint error {err:.3f} palm lengths")

    def test_noisy_depth_stays_a_hand(self):
        # MediaPipe's finger depth off by up to ~0.3 palm lengths: the
        # fingers must still bend only toward the palm, in their own plane,
        # and the thumb must curl in one plane.
        truth, out = self.run_fit(True, [[0, 40, 50, 30]] * 4, [40, 10, 30, 20, 30, 20, 20, 20],
                                  [math.pi, 0.3, 0.1], depth_noise=0.1)
        unit = lambda v: v / np.linalg.norm(v)
        for joints in FINGERS:
            segs = [unit(out[joints[k + 1]] - out[joints[k]]) for k in range(3)]
            plane = unit(np.cross(segs[0], segs[1]))
            self.assertLess(abs(plane @ segs[2]), 0.05)  # middle and end joints are hinges
        t = [unit(out[k + 1] - out[k]) for k in range(1, 4)]
        self.assertLess(abs(t[2] @ unit(np.cross(t[0], t[1]))), 0.15)


class ProfileTest(unittest.TestCase):
    def test_round_trip(self):
        truth = posed_hand(True, [[0, 0, 0, 0]] * 4, [40, 0, 30, 10, 20, 10, 10, 10], [math.pi, 0, 0])
        img = truth[:, :2] * 300.0 + np.array([600.0, 400.0])
        fitter = HandFitter(True)
        fitter.palm = fitter.palm * np.array([1.1, 1.0, 1.0])  # a wider palm than the default
        fitter.lengths = fitter.lengths * 1.05
        fitter.calibrated = True
        saved = fitter.profile()
        loaded = HandFitter(True)
        self.assertIsNone(loaded.profile())
        self.assertIsNone(loaded.load_profile(saved))
        self.assertTrue(loaded.calibrated)
        np.testing.assert_allclose(loaded.palm, fitter.palm, atol=1e-4)
        np.testing.assert_allclose(loaded.lengths, fitter.lengths, atol=1e-4)
        self.assertIsNotNone(loaded.fit(img, truth * 0.09, 0.0))

    def test_refuses_bad_data(self):
        fitter = HandFitter(False)
        good = HandFitter(False)
        good.calibrated = True
        bad = dict(good.profile(), lengths=[1.0, 2.0])
        self.assertIsNotNone(fitter.load_profile(bad))
        self.assertIsNotNone(fitter.load_profile(dict(good.profile(), lengths=(good.lengths * 5).tolist())))
        self.assertIsNotNone(fitter.load_profile({"palm": "x"}))
        self.assertFalse(fitter.calibrated)


class RollSweep(unittest.TestCase):
    """Palm down -> palm up -> palm down with other proportions than the
    fitter's, noisy and compressed 3D cues, and frames where a depth cue has
    the wrong sign: the palm must never turn the wrong way round."""

    def sweep(self, is_right, bad_world, bad_depth):
        rng = np.random.default_rng(3)
        hand = HandFitter(is_right)
        hand.lengths = hand.lengths * rng.uniform(0.9, 1.1, hand.lengths.shape)
        hand.fingers = np.zeros((4, 4)); hand.fingers[:, 1:] = math.radians(15)
        hand.thumb = np.radians([30, 10, 20, 10, 15, 5, 10, 0])
        local = hand.local_points()
        fitter = HandFitter(is_right)
        rolls = list(np.linspace(0, 175, 45)) + list(np.linspace(175, 0, 45))
        worst = 0.0
        for k, roll in enumerate(rolls):
            rot = rotation_matrix([0.0, math.radians(roll) * (1 if is_right else -1), 0.0])
            cam = local @ rot.T
            img = cam[:, :2] * 250.0 + rng.normal(0, 1.5, (21, 2))
            depth = cam[:, 2] * 200.0 + rng.normal(0, 4.0, 21)
            world = cam * 0.09 * np.array([1, 1, 0.6]) + rng.normal(0, 0.004, (21, 3))
            if bad_world(k): world[:, 2] *= -1
            if bad_depth(k): depth = -depth
            out = fitter.fit(img, world, k * 33.0, depth)
            normal = lambda p: np.cross(p[5] - p[17], p[9] - p[0])
            n_out, n_true = normal(out), normal(cam)
            cos = n_out @ n_true / np.linalg.norm(n_out) / np.linalg.norm(n_true)
            worst = max(worst, math.degrees(math.acos(np.clip(cos, -1, 1))))
        return worst

    def test_clean(self):
        for is_right in (True, False):
            self.assertLess(self.sweep(is_right, lambda k: False, lambda k: False), 60.0)

    def test_world_depth_wrong_at_edge_on(self):
        for is_right in (True, False):
            self.assertLess(self.sweep(is_right, lambda k: 20 <= k <= 30, lambda k: False), 60.0)

    def test_both_cues_wrong_briefly(self):
        for is_right in (True, False):
            bad = lambda k: k in (22, 23, 24, 60)
            self.assertLess(self.sweep(is_right, bad, bad), 60.0)

if __name__ == "__main__":
    unittest.main()
