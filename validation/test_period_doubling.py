"""Grid generation, octave classification and PVQD checks of period_doubling.py."""

from collections import Counter
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock
import wave

import numpy as np

import period_doubling as pd

HAVE_SCIPY = importlib.util.find_spec("scipy") is not None


def onsets(x):
    """Samples where the flow leaves zero."""
    flow = np.cumsum(x)
    on = (np.abs(flow) > 1e-12) & (np.abs(np.r_[0.0, flow[:-1]]) <= 1e-12)
    return np.flatnonzero(on)


class GridTests(unittest.TestCase):
    def test_parameters_names_and_seeds(self):
        jobs = pd.grid_jobs()
        self.assertEqual(len(jobs), 1440)
        self.assertEqual(len({j[0] for j in jobs}), 1440)
        self.assertEqual([j[7] for j in jobs], list(range(1000, 2440)))
        self.assertEqual(jobs[0], ("dbl_F100_a00_p00_clean_inf_16000.wav", 100, 0, 0, "clean", None, 16000, 1000))
        self.assertEqual(jobs[-1][0], "dbl_F300_a50_p05_natural_20_48000.wav")
        cells = Counter((j[2], j[3]) for j in jobs)
        self.assertEqual(len(cells), 15)
        self.assertEqual(set(cells.values()), {96})
        self.assertEqual(Counter(j[1] for j in jobs), {F: 360 for F in (100, 150, 220, 300)})

    def test_odd_cycles_have_reduced_amplitude(self):
        sr, F = 16000, 100
        flow = np.cumsum(pd.source(F, 0.5, 0, sr, 0.2, False, 0))
        T = sr // F
        peaks = np.array([flow[k * T:(k + 1) * T].max() for k in range(20)])
        np.testing.assert_allclose(peaks[0::2], 1.0, atol=1e-9)
        np.testing.assert_allclose(peaks[1::2], 0.5, atol=1e-9)

    def test_even_and_odd_periods_alternate(self):
        sr, F, p = 16000, 100, 0.2
        gaps = np.diff(onsets(pd.source(F, 0, p, sr, 0.5, False, 0)))
        np.testing.assert_allclose(gaps[0::2], 160 * (1 + p / 2), atol=1)
        np.testing.assert_allclose(gaps[1::2], 160 * (1 - p / 2), atol=1)

    def test_natural_base_follows_the_seed(self):
        a = pd.source(150, 0.2, 0, 16000, 0.3, True, 5)
        np.testing.assert_array_equal(a, pd.source(150, 0.2, 0, 16000, 0.3, True, 5))
        self.assertFalse(np.array_equal(a, pd.source(150, 0.2, 0, 16000, 0.3, True, 6)))
        np.testing.assert_array_equal(pd.source(150, 0.2, 0, 16000, 0.3, False, 5),
                                      pd.source(150, 0.2, 0, 16000, 0.3, False, 6))

    @unittest.skipUnless(HAVE_SCIPY, "needs SciPy")
    def test_render_is_deterministic(self):
        job = ("x.wav", 150, 0.2, 0.02, "natural", 20, 16000, 1234)
        pcm = pd.render(job)
        self.assertEqual(pcm, pd.render(job))
        self.assertNotEqual(pcm, pd.render(job[:7] + (1235,)))
        samples = np.frombuffer(pcm, "<i2")
        self.assertEqual(len(samples), 16000)
        self.assertEqual(int(np.abs(samples.astype(int)).max()), 29490)

    @unittest.skipUnless(HAVE_SCIPY, "needs SciPy")
    def test_ground_truth_separates_flat_and_strongly_doubled(self):
        self.assertLess(pd.ground_truth(150, 0, 0, 16000), -60)
        self.assertGreater(pd.ground_truth(150, 0.9, 0, 16000), -10)

    def test_type_thresholds(self):
        self.assertEqual([pd.ground_truth_type(v) for v in (-9.99, -10, -19.99, -20, -100)],
                         ["type2", "type1_audible", "type1_audible", "type1", "type1"])


class OctaveTests(unittest.TestCase):
    def test_report_octave_against_the_designed_period(self):
        cases = {150: "short", 130: "short", 170: "short", 75: "long", 61: "long", 89: "long",
                 59: "other", 100: "other", 181: "other", 300: "other", float("nan"): "none"}
        for f0, want in cases.items():
            with self.subTest(f0=f0):
                self.assertEqual(pd.report_octave(f0, 150), want)

    def test_ratio_octave(self):
        ratios = [1.0, 0.81, 1.19, 0.5, 0.41, 0.59, 2.0, 1.61, 2.39, 0.7, 1.4, 3.0, float("nan")]
        self.assertEqual(list(pd.ratio_octave(ratios)),
                         ["same"] * 3 + ["low"] * 3 + ["high"] * 3 + ["other"] * 3 + ["none"])

    def test_runs_of_at_least_five(self):
        mask = [1, 1, 1, 1, 1, 0, 1, 1, 1, 1, 1, 1, 0, 1, 1, 1, 1]
        self.assertEqual(pd.count_runs(np.array(mask, dtype=bool)), 2)
        self.assertEqual(pd.count_runs(np.zeros(4, dtype=bool)), 0)

    def test_frames_voiced_by_both_only(self):
        op = [100, 50, 200, 0, 100, 130, 50, 50, 50, 50, 50]
        pr = [100, 100, 100, 100, 0, 100, 100, 100, 100, 100, 100]
        self.assertEqual(pd.score_frames(op, pr),
                         {"both_voiced": 9, "same": 1, "low": 6, "high": 1, "other": 1,
                          "low_runs": 1, "high_runs": 0})

    def test_pooled_frames(self):
        a = {"both_voiced": 10, "same": 8, "low": 2, "high": 0, "other": 0, "low_runs": 0, "high_runs": 0}
        b = {"both_voiced": 30, "same": 22, "low": 0, "high": 6, "other": 2, "low_runs": 0, "high_runs": 1}
        out = pd.pool_frames([a, b])
        self.assertEqual((out["both_voiced"], out["same"], out["low"], out["high"], out["other"]),
                         (40, 30, 2, 6, 2))
        self.assertAlmostEqual(out["same_pct"], 75.0)
        self.assertEqual((out["files_with_low_frames"], out["files_with_high_frames"],
                          out["files_with_low_runs"], out["files_with_high_runs"]), (1, 1, 0, 1))


def tool(octave, jitter, shimmer):
    return {"octave": octave, "jitter_local": jitter, "shimmer_local": shimmer}


class SummaryTests(unittest.TestCase):
    def test_cells_types_and_f0(self):
        rows = []
        for a, p in pd.MODULATIONS:
            for F, shr, op, pr in ((100, -30.0, "short", "short"), (150, -5.0, "long", "other")):
                rows.append({"F": F, "a": a, "p": p, "shr_gt_db": shr, "type": pd.ground_truth_type(shr),
                             "openphon": tool(op, 0.01 if F == 100 else float("nan"), 0.1),
                             "praat": tool(pr, 0.02, 0.2 if F == 100 else 0.4)})
        out = pd.summarise_grid(rows)
        cell = out["cells"][0]
        self.assertEqual((cell["a"], cell["p"], cell["n_files"]), (0, 0, 2))
        self.assertEqual(cell["shr_gt_db"], {"median": -17.5, "min": -30.0, "max": -5.0})
        self.assertEqual(cell["types"], {"type2": 1, "type1_audible": 0, "type1": 1})
        self.assertEqual(cell["openphon"]["octave"], {"short": 1, "long": 1, "other": 0, "none": 0})
        self.assertEqual(cell["openphon"]["jitter_local_median"], 0.01)
        self.assertEqual(cell["openphon"]["n_jitter_defined"], 1)
        self.assertAlmostEqual(cell["praat"]["shimmer_local_median"], 0.3)
        self.assertEqual(out["by_type"]["type2"]["n_files"], 15)
        self.assertEqual(out["by_type"]["undoubled"]["n_files"], 2)
        self.assertEqual(out["by_f0_modulated"]["150"]["n_files"], 14)
        self.assertEqual(out["by_f0_modulated"]["150"]["praat"]["other"], 14)
        self.assertEqual(out["by_f0_modulated"]["220"]["n_files"], 0)


def write_pcm(path, samples, sr=25000):
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(sr)
        w.writeframes(np.asarray(samples, dtype="<i2").tobytes())


class PvqdTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.original = self.root / "original.wav"
        write_pcm(self.original, np.arange(1000))
        self.excerpt = pd.cut_excerpt(self.original, 100, 300)
        self.selection = {"recordings": [{
            "file": "PT000_ENSS.wav", "url": "https://example.invalid/x",
            "sha256": pd.sha256(self.original),
            "excerpt": {"start_frame": 100, "end_frame": 300,
                        "sha256": hashlib.sha256(self.excerpt).hexdigest()}}]}

    def fake_download(self, data):
        return lambda url, dest: dest.write_bytes(data)

    def test_excerpt_copies_frames_unchanged(self):
        path = self.root / "cut.wav"
        path.write_bytes(self.excerpt)
        with wave.open(str(path)) as w:
            self.assertEqual(w.getframerate(), 25000)
            np.testing.assert_array_equal(np.frombuffer(w.readframes(w.getnframes()), "<i2"),
                                          np.arange(100, 300))

    def test_verified_download_and_excerpt(self):
        with mock.patch.object(pd, "download", self.fake_download(self.original.read_bytes())):
            out = pd.fetch_pvqd(self.selection, self.root / "cache")
        self.assertEqual(out["PT000_ENSS"].read_bytes(), self.excerpt)

    def test_changed_recording_rejected(self):
        with mock.patch.object(pd, "download", self.fake_download(b"changed")):
            with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                pd.fetch_pvqd(self.selection, self.root / "cache")
        self.assertEqual(list((self.root / "cache/source").iterdir()), [])

    def test_changed_excerpt_rejected(self):
        self.selection["recordings"][0]["excerpt"]["end_frame"] = 301
        with mock.patch.object(pd, "download", self.fake_download(self.original.read_bytes())):
            with self.assertRaisesRegex(ValueError, "Excerpt SHA-256 mismatch"):
                pd.fetch_pvqd(self.selection, self.root / "cache")

    def test_committed_selection(self):
        sel = json.loads(pd.SELECTION.read_text())
        recs = sel["recordings"]
        self.assertEqual(len(recs), 40)
        cells = Counter((r["grbas_G_category"], r["sex"]) for r in recs)
        self.assertEqual(set(cells.values()), {5})
        kept = [r for r in recs if r["excerpt"]]
        self.assertEqual(len(kept), 38)
        self.assertEqual(sorted(r["participant"] for r in recs if not r["excerpt"]), ["PT058", "PT084"])
        for r in kept:
            ex = r["excerpt"]
            self.assertLessEqual(ex["end_frame"] - ex["start_frame"], 3 * ex["sample_rate"] + 1)
            self.assertRegex(r["sha256"] + ex["sha256"], r"^[0-9a-f]{128}$")
        self.assertIn("PT051", {r["participant"] for r in kept})


if __name__ == "__main__":
    unittest.main()
