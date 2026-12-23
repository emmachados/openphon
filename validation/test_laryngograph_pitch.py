"""Scoring rules and reference grids of laryngograph_pitch.py."""
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

import gridalign
import laryngograph_pitch as lp
import pitch_corpora as pc


class CountTests(unittest.TestCase):
    def test_voicing_gross_and_octave_errors(self):
        ref_v = np.array([1, 1, 1, 1, 1, 1, 0, 0, 1], bool)
        f_ref = np.array([100, 100, 100, 100, 100, 100, 0, 0, 100.0])
        tool_v = np.array([1, 1, 1, 1, 1, 1, 1, 0, 0], bool)
        f_tool = np.array([100, 119, 121, 52, 230, 150, 120, 0, 0.0])
        k, cents = lp.counts(ref_v, f_ref, tool_v, f_tool)
        self.assertEqual((k["misses"], k["false_alarms"], k["n_both_voiced"]), (1, 1, 6))
        self.assertEqual((k["gross"], k["oct_down"], k["oct_up"], k["fine_n"]), (4, 1, 1, 2))
        np.testing.assert_allclose(sorted(cents), [0.0, 1200 * np.log2(1.19)])
        r = lp.rates(k, cents)
        self.assertAlmostEqual(r["vde"], 2 / 9)
        self.assertAlmostEqual(r["gpe"], 4 / 6)

    def test_rates_without_frames(self):
        k, cents = lp.counts(np.zeros(0, bool), np.zeros(0), np.zeros(0, bool), np.zeros(0))
        r = lp.rates(k, cents)
        self.assertIsNone(r["vde"])
        self.assertIsNone(r["fine_median_cents"])


class InterpolationTests(unittest.TestCase):
    def test_f0_between_bracketing_voiced_frames(self):
        t = 0.010 + 0.01 * np.arange(5)
        f = np.array([100, 110, 0, 130, 140.0])
        grid = t + 0.004
        s, present, _ = gridalign.sample_onto(t, f, grid)
        out = lp.interp_track(t, f, grid, s, present)
        self.assertAlmostEqual(out[0], 104.0)
        self.assertEqual(out[1], 110.0)  # next frame unvoiced: sampled value kept
        self.assertEqual(out[2], 0.0)
        self.assertAlmostEqual(out[3], 134.0)
        self.assertEqual(out[4], 140.0)  # no frame after the last


class ReferenceTests(unittest.TestCase):
    def test_fda_grid_is_balanced_between_the_first_build_and_praat(self):
        with tempfile.TemporaryDirectory() as tmp:
            wav, fx = Path(tmp) / "x.wav", Path(tmp) / "x.fx"
            pc.write_wav(wav, np.zeros(20000, int), 20000)
            fx.write_bytes(b"h\x0c\n100 100\n200 200\n")
            tr = {"a": (0.012 + 0.01 * np.arange(99), None), "b": (0.012 + 0.01 * np.arange(99), None),
                  "Praat": (0.016 + 0.01 * np.arange(98), None)}
            grid, f_ref, code = lp.reference("fda", {"wav": wav, "ref": fx}, tr)
            self.assertAlmostEqual(grid[0], 0.004)
            self.assertAlmostEqual(grid[1] - grid[0], 0.01)
            i = int(np.argmin(np.abs(grid - 0.154)))
            self.assertEqual(code[i], "V")
            self.assertAlmostEqual(f_ref[i], 154.0)
            self.assertEqual(code[0], "U")


class ReadingTests(unittest.TestCase):
    def test_frames_are_scored_where_every_tool_has_one(self):
        code = np.array(["V", "V", "U", "X", "V"])
        f_ref = np.array([100, 100, 0, 0, 100.0])
        a, praat = np.array([100, 0, 90, 90, 100.0]), np.array([100, 100, 0, 0, 100.0])
        read = {"a": (a, a, np.array([1, 1, 1, 1, 0], bool)), "Praat": (praat, praat, np.ones(5, bool))}
        out = lp.tally(f_ref, code, read)
        self.assertEqual((out["n_uncertain"], out["n_uncovered"]), (1, 1))
        k = out["tools"]["a"][0]
        self.assertEqual((k["n_scored"], k["misses"], k["false_alarms"]), (3, 1, 1))
        self.assertEqual(out["tools"]["a_vs_Praat"][0]["misses"], 1)

    def test_the_measured_reading_moves_the_trackers_and_not_the_reference(self):
        asked = []

        def tracks_at(_, __, times):
            asked.append(times)
            return {"a": np.full(len(times), np.nan), "Praat": np.zeros(len(times))}

        t = 0.005 + 0.01 * np.arange(3)
        reference = t, np.array([100, 0, 0.0]), np.array(["V", "U", "X"])
        with patch.object(pc, "keele_reference", lambda _: reference), patch.object(pc, "tracks_at", tracks_at):
            _, code, read = lp.measured("keele", {"ref": "x", "wav": "y"}, {}, -0.0047)
        np.testing.assert_allclose(asked[0], t - 0.0047)
        self.assertEqual(list(code), ["V", "U", "X"])
        self.assertFalse(read["a"][2].any())
        self.assertTrue(read["Praat"][2].all())


if __name__ == "__main__":
    unittest.main()
