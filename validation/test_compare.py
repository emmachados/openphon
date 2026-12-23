"""Truth tables, frame matching and pole assignment used by compare.py."""

import itertools
import json
import re
import tempfile
import types
import unittest
from pathlib import Path
from unittest.mock import patch

import numpy as np

import compare
from compare import (FORMANT_TRUTH, MISSING_COST_HZ, TRUTH_F0, TRUTH_UNVOICED,
                     assign_poles, formant_truth_scores, frame_voiced_mask,
                     match_coverage, match_frames, read_csv, truth_scores)
from synthesize import VOWELS

MALE_A = (700.0, 1220.0, 2600.0, 3500.0)
TIMES = np.round(np.arange(101) * 0.01, 10)


def assignment_cost(reported, truth, pick):
    return sum(MISSING_COST_HZ if j is None else abs(reported[j] - truth[i])
               for i, j in enumerate(pick))


def brute_force_cost(reported, truth):
    """Cheapest order-preserving partial assignment, by enumeration."""
    best = float("inf")
    n_t, n_r = len(truth), len(reported)
    for k in range(min(n_t, n_r) + 1):
        for ti in itertools.combinations(range(n_t), k):
            for rj in itertools.combinations(range(n_r), k):
                pick = [None] * n_t
                for i, j in zip(ti, rj):
                    pick[i] = j
                best = min(best, assignment_cost(reported, truth, pick))
    return best


class TruthTableTests(unittest.TestCase):
    def test_every_synthesised_vowel_has_its_truth(self):
        for name, f0, formants in VOWELS:
            self.assertEqual(TRUTH_F0[name](0.3), f0)
            self.assertEqual(FORMANT_TRUTH[name](0.3),
                             tuple(f for f, _ in formants[:4]))

    def test_glide_and_transition_truth_match_synthesis(self):
        glide = TRUTH_F0["male_a_glide_100_200"]
        self.assertAlmostEqual(glide(0.0), 100.0)
        self.assertAlmostEqual(glide(0.75), 150.0)
        self.assertAlmostEqual(glide(1.5), 200.0)
        ba = FORMANT_TRUTH["ba_110"]
        self.assertEqual(ba(0.0)[:2], (250.0, 900.0))
        self.assertAlmostEqual(ba(0.04)[0], 475.0)
        self.assertEqual(ba(0.5), MALE_A)
        ai = FORMANT_TRUTH["ai_diphthong_120"]
        self.assertEqual(ai(0.0), MALE_A)
        np.testing.assert_allclose(ai(0.8)[:2], (300.0, 2300.0))

    def test_unvoiced_files_have_no_f0_truth(self):
        for stem in TRUTH_UNVOICED:
            self.assertNotIn(stem, TRUTH_F0)
            self.assertIn(stem, FORMANT_TRUTH)


class ReadCsvTests(unittest.TestCase):
    def test_columns_are_named_float_arrays(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "t.csv"
            path.write_text("time_s,f0_hz\n0.005,0\n0.015,110.5\n")
            cols = read_csv(path)
        np.testing.assert_array_equal(cols["time_s"], [0.005, 0.015])
        np.testing.assert_array_equal(cols["f0_hz"], [0.0, 110.5])


class MatchFramesTests(unittest.TestCase):
    def test_identical_grids_pair_index_for_index(self):
        t = np.arange(10) * 0.01
        self.assertEqual(match_frames(t, t), [(i, i) for i in range(10)])

    def test_offset_inside_and_outside_the_tolerance(self):
        t = np.arange(10) * 0.01
        self.assertEqual(match_frames(t, t + 0.003), [(i, i) for i in range(10)])
        # 6 ms late on a 10 ms hop is 4 ms early against the next frame.
        self.assertEqual(match_frames(t, t + 0.006), [(i, i - 1) for i in range(1, 10)])
        self.assertEqual(match_frames(t, t + 1.0), [])
        self.assertEqual(match_frames(t, np.zeros(0)), [])

    def test_coverage_exposes_frames_answering_twice(self):
        got = np.array([0.0, 0.01, 0.02])
        ref = np.array([0.0, 0.004, 0.01, 0.014, 0.02, 0.024])
        pairs = match_frames(ref, got)
        cov = match_coverage(ref, got, pairs)
        self.assertEqual(cov["n_matched"], 6)
        self.assertEqual(cov["n_got_distinct"], 3)
        self.assertEqual(cov["matched_pct"], 100.0)
        self.assertAlmostEqual(cov["median_offset_ms"], 2.0)
        self.assertAlmostEqual(cov["max_offset_ms"], 4.0)

    def test_coverage_of_an_empty_match(self):
        cov = match_coverage(np.arange(5) * 0.01, np.zeros(0), [])
        self.assertEqual(cov["matched_pct"], 0.0)
        self.assertTrue(np.isnan(cov["median_offset_ms"]))


class TruthScoresTests(unittest.TestCase):
    def test_perfect_track(self):
        self.assertEqual(truth_scores("male_a_110", TIMES, np.full(101, 110.0)),
                         (100.0, 0.0, 0.0))

    def test_edges_are_excluded(self):
        f0 = np.full(101, 110.0)
        f0[:5] = 0.0
        f0[-5:] = 440.0
        self.assertEqual(truth_scores("male_a_110", TIMES, f0), (100.0, 0.0, 0.0))

    def test_recall_deviation_and_gross_errors(self):
        f0 = np.full(101, 111.0)
        interior = np.flatnonzero((TIMES >= 0.05) & (TIMES <= 0.95))
        self.assertEqual(len(interior), 91)
        f0[interior[:9]] = 220.0
        f0[interior[9:19]] = 0.0
        recall, med, gross = truth_scores("male_a_110", TIMES, f0)
        self.assertAlmostEqual(recall, 100.0 * 81 / 91)
        self.assertAlmostEqual(med, 1.0)
        self.assertAlmostEqual(gross, 100.0 * 9 / 81)

    def test_glide_is_scored_against_the_time_varying_truth(self):
        t = np.round(np.arange(151) * 0.01, 10)
        _, med, gross = truth_scores("male_a_glide_100_200", t, 100.0 + 100.0 * t / 1.5)
        self.assertAlmostEqual(med, 0.0, places=9)
        self.assertEqual(gross, 0.0)

    def test_whisper_reports_voiced_percentage(self):
        recall, med, gross = truth_scores("whisper_a", TIMES, np.zeros(101))
        self.assertEqual(recall, 0.0)
        self.assertTrue(np.isnan(med) and np.isnan(gross))

    def test_unknown_stem_has_no_score(self):
        self.assertIsNone(truth_scores("cp01_01", TIMES, np.zeros(101)))


class AssignPolesTests(unittest.TestCase):
    def test_spurious_low_pole_is_skipped(self):
        self.assertEqual(assign_poles([300, 700, 1220, 2600, 3500], MALE_A),
                         [1, 2, 3, 4])

    def test_missing_pole_is_left_unmatched_where_it_is_missing(self):
        self.assertEqual(assign_poles([700, 2600, 3500], MALE_A), [0, None, 1, 2])

    def test_large_error_is_kept_not_dropped(self):
        self.assertEqual(assign_poles([1500], [500]), [0])

    def test_nothing_reported(self):
        self.assertEqual(assign_poles([], MALE_A), [None] * 4)
        self.assertEqual(assign_poles([500.0], []), [])

    def test_matches_exhaustive_search(self):
        rng = np.random.default_rng(7)
        for _ in range(300):
            truth = sorted(rng.uniform(200, 5000, size=rng.integers(1, 5)))
            reported = sorted(rng.uniform(200, 5500, size=rng.integers(0, 6)))
            pick = assign_poles(reported, truth)
            self.assertEqual(len(pick), len(truth))
            taken = [j for j in pick if j is not None]
            self.assertEqual(taken, sorted(set(taken)))
            self.assertEqual(sum(j is None for j in pick),
                             max(0, len(truth) - len(reported)))
            self.assertAlmostEqual(assignment_cost(reported, truth, pick),
                                   brute_force_cost(reported, truth), places=6)


class FormantTruthScoresTests(unittest.TestCase):
    def columns(self, *values):
        return {k: np.full(len(TIMES), float(v)) for k, v in enumerate(values, 1)}

    def test_perfect_track(self):
        out = formant_truth_scores("male_a_110", TIMES, self.columns(*MALE_A), 4)
        self.assertEqual(out["n_frames"], 91)
        self.assertEqual(out["pct_label_shift"], 0.0)
        self.assertEqual(out["pct_pole_unmatched"], 0.0)
        for k in range(1, 5):
            self.assertEqual(out["labelled"][f"F{k}"]["rmse_hz"], 0.0)
            self.assertEqual(out["labelled"][f"F{k}"]["n_missing"], 0)
            self.assertEqual(out["assigned"][f"F{k}"]["n"], 91)

    def test_spurious_pole_shifts_labels_but_not_assignment(self):
        out = formant_truth_scores("male_a_110", TIMES,
                                   self.columns(300, *MALE_A), 5)
        self.assertEqual(out["pct_label_shift"], 100.0)
        self.assertEqual(out["labelled"]["F1"]["median_signed_err_hz"], -400.0)
        self.assertEqual(out["labelled"]["F2"]["median_signed_err_hz"], -520.0)
        for k in range(1, 5):
            self.assertEqual(out["assigned"][f"F{k}"]["rmse_hz"], 0.0)

    def test_systematic_offset_is_signed(self):
        out = formant_truth_scores("male_a_110", TIMES,
                                   self.columns(*(f + 30 for f in MALE_A)), 4)
        self.assertEqual(out["labelled"]["F2"]["median_signed_err_hz"], 30.0)
        self.assertEqual(out["labelled"]["F2"]["median_abs_err_hz"], 30.0)

    def test_fewer_columns_than_poles_scores_only_those_columns(self):
        out = formant_truth_scores("male_a_110", TIMES, self.columns(*MALE_A[:3]), 3)
        self.assertEqual(set(out["labelled"]), {"F1", "F2", "F3"})
        self.assertEqual(out["pct_pole_unmatched"], 100.0)
        self.assertNotIn("F4", out["assigned"])

    def test_top_slot_missing_is_unmatched_not_shifted(self):
        out = formant_truth_scores("male_a_110", TIMES,
                                   self.columns(700, 1220, 2600, 0), 4)
        self.assertNotIn("F4", out["labelled"])
        self.assertEqual(out["pct_pole_unmatched"], 100.0)
        self.assertEqual(out["pct_label_shift"], 0.0)

    def test_middle_slot_missing_is_unmatched_not_shifted(self):
        out = formant_truth_scores("male_a_110", TIMES,
                                   self.columns(700, 0, 2600, 3500), 4)
        self.assertEqual(out["pct_pole_unmatched"], 100.0)
        self.assertEqual(out["pct_label_shift"], 0.0)

    def test_unknown_stem_or_empty_track(self):
        self.assertIsNone(formant_truth_scores("cp01_01", TIMES, self.columns(*MALE_A), 4))
        self.assertIsNone(formant_truth_scores("male_a_110", np.zeros(0), {}, 0))

    def test_nothing_reported_has_no_score(self):
        self.assertIsNone(formant_truth_scores("male_a_110", TIMES,
                                               self.columns(0, 0, 0), 3))


class FrameVoicedMaskTests(unittest.TestCase):
    def test_requires_both_trackers_voiced_within_six_ms(self):
        rp = {"time_s": np.array([0.00, 0.01, 0.02, 0.03]),
              "f0_hz": np.array([100.0, 100.0, 0.0, 100.0])}
        gp = {"time_s": np.array([0.002, 0.012, 0.022, 0.032]),
              "f0_hz": np.array([100.0, 0.0, 100.0, 100.0])}
        mask = frame_voiced_mask(np.array([0.0, 0.01, 0.02, 0.03, 0.05]), rp, gp)
        np.testing.assert_array_equal(mask, [True, False, False, True, False])


class BuildTests(unittest.TestCase):
    """The two formant tracks of a tracks_csv build."""

    def write(self, track):
        header = ",".join(["time_s", *(f"f{k}_hz" for k in range(1, 6)), *(f"b{k}_hz" for k in range(1, 6))])
        calls = []

        def binary(command, **_):
            calls.append(command)
            (Path(command[2]) / "a.formant.csv").write_text(f"{header}\n0.1,500,1500,2500,0,0,80,565,100,0,0\n")

        with tempfile.TemporaryDirectory() as tmp, patch.object(compare.subprocess, "run", binary):
            cols = compare.write_tracks("exe", "a.wav", tmp, track)
        return calls[0][3:], cols

    def test_each_track_has_its_argument(self):
        arguments, cols = self.write("unfiltered")
        self.assertEqual(arguments, ["raw"])
        self.assertEqual(cols["b2_hz"][0], 565)

    def test_a_filtered_track_with_a_wide_candidate_is_an_error(self):
        with self.assertRaisesRegex(ValueError, "over the limit"):
            self.write("filtered")

    def test_the_operating_point_names_the_limit_as_the_filter_s(self):
        def reply(limit):
            text = json.dumps({"unvoiced_cost": 0.475, "formant_max_bandwidth_hz": limit})
            return patch.object(compare.subprocess, "run", lambda *_, **__: types.SimpleNamespace(stdout=text))

        with reply(400):
            self.assertEqual(compare.operating_point("exe"),
                             {"unvoiced_cost": 0.475, "formant_filter_max_bandwidth_hz": 400})
        with reply(600), self.assertRaises(ValueError):
            compare.operating_point("exe")


class PublishedGateTests(unittest.TestCase):
    """The gates in code are the targets docs/VALIDATION.md publishes."""

    LABELS = {
        "Voicing agreement": "voicing_agreement_pct",
        "Median absolute F0 deviation": "f0_median_dev_hz",
        "F1 RMSE": "f1_rmse_hz", "F2 RMSE": "f2_rmse_hz", "F3 RMSE": "f3_rmse_hz",
        "Median absolute F1 deviation": "f1_median_dev_hz",
        "Median absolute F2 deviation": "f2_median_dev_hz",
        "Median absolute F3 deviation": "f3_median_dev_hz",
    }

    def published(self, caption):
        text = (Path(compare.HERE).parent / "docs" / "VALIDATION.md").read_text()
        lines = text.splitlines()
        start = next(i for i, line in enumerate(lines) if line.startswith(f"| {caption}"))
        targets = {}
        for line in lines[start + 2:]:
            if not line.startswith("|"):
                break
            cells = [c.strip() for c in line.strip("|").split("|")]
            targets[self.LABELS[cells[0]]] = float(re.sub(r"[^0-9.]", "", cells[2]))
        return lines[start], targets

    def test_synthetic_gates(self):
        header, targets = self.published("Synthetic metric")
        self.assertEqual(targets, compare.GATES)
        stress = {"male_a_110_snr10", "male_a_80_jitter2"}
        n = int(re.search(r"(\d+) recordings", header).group(1))
        self.assertEqual(len(set(FORMANT_TRUTH) - stress), n)

    def test_public_gates(self):
        _, targets = self.published("Public evaluation metric")
        self.assertEqual(targets, compare.REAL_GATES)


if __name__ == "__main__":
    unittest.main()
