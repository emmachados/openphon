"""Closure detection, frame classes and octave scoring of egg_octave.py."""
import importlib.util
import unittest

import numpy as np

import egg_octave as eo

HAVE_SCIPY = importlib.util.find_spec("scipy") is not None
SR = 20000


def egg(periods_ms, amplitudes, bump=0.0):
    """Contact signal: a 0.6 ms rise at each onset, contact held for 40 % of
    the period and released over 20 %. `bump` adds a smaller rise 1.5 ms after
    the first."""
    onsets = np.cumsum([0.0] + list(periods_ms))[:-1] / 1000 + 0.05
    n = int((onsets[-1] + periods_ms[-1] / 1000 + 0.05) * SR)
    y = np.zeros(n)
    for t0, T, a in zip(onsets, np.array(periods_ms) / 1000, amplitudes):
        i = np.arange(int(t0 * SR), int((t0 + T) * SR))
        tau = i / SR - t0
        rise = 0.0006
        v = np.where(tau < rise, 0.5 * (1 - np.cos(np.pi * tau / rise)), 1.0)
        v = np.where(tau > 0.4 * T, np.cos(0.5 * np.pi * np.clip((tau - 0.4 * T) / (0.2 * T), 0, 1)), v)
        if bump:
            b = np.clip((tau - 0.0015) / rise, 0, 1)
            v = v + np.where(tau < 0.4 * T, bump * 0.5 * (1 - np.cos(np.pi * b)), 0.0)
        y[i] += a * v
    return y, onsets


def per_cycle(c, onsets, period):
    """Closures found in each cycle but the first and last, from 1 ms before
    its onset."""
    return [int(((c >= t - 0.001) & (c < t + period - 0.001)).sum()) for t in onsets[1:-1]]


@unittest.skipUnless(HAVE_SCIPY, "needs SciPy")
class ClosureTests(unittest.TestCase):
    def test_one_closure_per_cycle_at_the_contact_rise(self):
        y, onsets = egg([8.0] * 60, [1.0] * 60)
        c, h = eo.closures(y, SR)
        inner = onsets[2:-2]
        nearest = c[np.abs(c[:, None] - inner[None, :]).argmin(axis=0)]
        np.testing.assert_allclose(nearest - inner, 0.0003, atol=0.0002)
        self.assertEqual(per_cycle(c, onsets, 0.008), [1] * (len(onsets) - 2))
        self.assertTrue(np.all(h > 0))

    def test_a_secondary_peak_inside_the_contact_phase_starts_no_cycle(self):
        y, onsets = egg([8.0] * 60, [1.0] * 60, bump=0.15)
        c, _ = eo.closures(y, SR)
        self.assertEqual(per_cycle(c, onsets, 0.008), [1] * (len(onsets) - 2))

    def test_criterion_level_decides_whether_a_weak_contact_counts(self):
        y, onsets = egg([8.0] * 60, [1.0, 0.4] * 30)
        long_, _ = eo.closures(y, SR, 0.5)
        short, _ = eo.closures(y, SR, 0.25)
        self.assertLess(abs(np.median(np.diff(long_)) - 0.016), 0.0005)
        self.assertLess(abs(np.median(np.diff(short)) - 0.008), 0.0005)

    def test_silence_has_no_closures(self):
        y, _ = egg([8.0] * 30, [1.0] * 30)
        x = np.concatenate([y, np.zeros(SR)])
        c, _ = eo.closures(x, SR)
        self.assertTrue(np.all(c < len(y) / SR))


class ClassTests(unittest.TestCase):
    def frame(self, intervals, heights=None, t_index=5):
        c = np.cumsum([0.0] + list(intervals))
        h = np.ones(len(c)) if heights is None else np.asarray(heights, float)
        t = np.array([c[t_index] + 1e-4])
        return {k: v[0] for k, v in eo.classify(c, h, t).items()}

    def test_regular(self):
        f = self.frame([0.008] * 12)
        self.assertEqual(eo.CLS[f["cls"]], "regular")
        self.assertAlmostEqual(f["f_ref"], 125.0)

    def test_alternating_periods_give_short_and_long_readings(self):
        f = self.frame([0.0092, 0.0068] * 6)
        self.assertEqual(eo.CLS[f["cls"]], "alternating")
        self.assertAlmostEqual(f["f_s"], 1 / 0.008)
        self.assertAlmostEqual(f["f_l"], 1 / 0.016)

    def test_alternating_heights(self):
        f = self.frame([0.008] * 12, [1.0, 0.75] * 6 + [1.0])
        self.assertEqual(eo.CLS[f["cls"]], "alternating")

    def test_alternation_below_ten_per_cent_is_regular(self):
        f = self.frame([0.0086, 0.0074] * 6)
        self.assertEqual(eo.CLS[f["cls"]], "regular")

    def test_irregular(self):
        f = self.frame([0.008] * 5 + [0.0115] + [0.008] * 6)
        self.assertEqual(eo.CLS[f["cls"]], "irregular")

    def test_gaps_and_short_chains(self):
        self.assertEqual(eo.CLS[self.frame([0.008] * 4 + [0.03] + [0.008] * 6, t_index=4)["cls"]], "egg_unvoiced")
        self.assertEqual(eo.CLS[self.frame([0.008] * 3 + [0.03] + [0.008] * 6, t_index=1)["cls"]], "short_chain")
        out = eo.classify(np.array([0.1]), np.ones(1), np.array([0.1]))
        self.assertEqual(out["cls"][0], 0)


class SelectionTests(unittest.TestCase):
    def test_ptdb_needs_all_three_files(self):
        idx = []
        for k in range(3):
            for kind, ext in (("MIC", "wav"), ("LAR", "wav"), ("REF", "f0")):
                if not (k == 1 and kind == "LAR"):
                    idx.append((f"SPEECH DATA/FEMALE/{kind}/F01/{kind.lower()}_F01_si{k}.{ext}", 1, 1, 0, 8, 0))
        idx.append(("SPEECH DATA/FEMALE/MIC/", 0, 0, 0, 0, 0))
        self.assertEqual(eo.ptdb_triples(idx), ["F01_si0", "F01_si2"])


class ScoreTests(unittest.TestCase):
    def test_bands(self):
        f = np.array([100, 119, 121, 50, 39, 200, 239, 241, 0, 75])
        codes = [eo.SCORES[k] for k in eo.score(f, np.full(len(f), 100.0))]
        self.assertEqual(codes, ["same", "same", "other", "low", "other", "high", "high", "other", "unvoiced", "other"])

    def test_follow_short_or_long(self):
        codes = eo.follow(np.array([200, 100, 150, 0]), np.full(4, 200.0), np.full(4, 100.0))
        self.assertEqual([eo.FOLLOW[k] for k in codes], ["short", "long", "other", "unvoiced"])

    def test_file_call(self):
        self.assertEqual([eo.call(v, 100) for v in (110, 52, 190, 150)], ["same", "low", "high", "other"])

    def test_moved_and_octave_apart(self):
        a, b = np.array([100, 100, 0, 200]), np.array([100.5, 102, 100, 100])
        np.testing.assert_array_equal(eo.moved(a, b), [False, True, False, True])
        np.testing.assert_array_equal(eo.octave_apart(a, b), [False, False, False, True])

    def test_tables_count_regular_frames_and_file_medians(self):
        n = 6
        z = {"t": np.arange(n) / 100, "id": np.array(["a"] * 3 + ["b"] * 3), "group": np.array(["female"] * n),
             "old": np.array([100, 50, 100, 200, 200, 0.0]), "new": np.array([100, 100, 100, 200, 200, 0.0]),
             "Praat": np.array([100, 50, np.nan, 200, 100, 0.0]), "published": np.full(n, np.nan)}
        for tag in eo.LEVELS:
            z[f"cls_{tag}"] = np.array([4, 4, 2, 4, 4, 4])
            z[f"f_ref_{tag}"] = np.array([100, 100, np.nan, 200, 200, 200.0])
            z[f"f_s_{tag}"] = np.array([np.nan, np.nan, 100, np.nan, np.nan, np.nan])
            z[f"f_l_{tag}"] = np.array([np.nan, np.nan, 50, np.nan, np.nan, np.nan])
        out = eo.tables("fda", z, ["old", "new"])["q50"]
        g = out["groups"]["all"]
        self.assertEqual(g["regular"]["old"], {"frames": 5, "same": 3, "low": 1, "high": 0, "other": 0, "unvoiced": 1})
        self.assertEqual(g["regular"]["Praat"]["frames"], 5)
        self.assertEqual(g["regular"]["Praat"]["low"], 2)
        self.assertEqual(g["alternating"]["new"]["short"], 1)
        self.assertNotIn("published", g["regular"])
        moved = g["subsets"]["new differs from old by more than 1 %"]
        self.assertEqual(moved["frames"], 1)
        self.assertEqual(moved["regular"]["new"]["same"], 1)
        # File a: old median 75 Hz over its regular frames against 100 Hz.
        self.assertEqual(out["files"]["all files with regular frames"]["old"],
                         {"same": 1, "low": 0, "high": 0, "other": 1, "none": 0})


if __name__ == "__main__":
    unittest.main()
