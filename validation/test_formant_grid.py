"""Per-cell scoring and exact pooling of the formant-error grid."""

import unittest

import numpy as np

from formant_grid import MARGIN_S, pooled, score

TIMES = np.round(np.arange(51) * 0.01, 10)
POLES = [600.0, 1700.0, 2600.0, 3500.0]


def cell(F, poles=POLES):
    return {"x": score(TIMES, np.asarray(F, dtype=float), poles)}


class ScoreTests(unittest.TestCase):
    def test_margins_are_excluded(self):
        F = np.tile(POLES, (51, 1))
        F[TIMES < MARGIN_S] = 0.0
        out = score(TIMES, F, POLES)
        interior = int(np.sum((TIMES >= MARGIN_S) & (TIMES <= TIMES.max() - MARGIN_S)))
        self.assertEqual(out["n_frames"], interior)
        self.assertEqual(out["pct_pole_unmatched"], 0.0)
        for k in range(1, 5):
            self.assertEqual(out["labelled"][f"F{k}"]["n_missing"], 0)
            self.assertEqual(out["labelled"][f"F{k}"]["rmse_hz"], 0.0)

    def test_spare_pole_shifts_labels_and_assignment_recovers_them(self):
        F = np.tile([300.0, *POLES], (51, 1))
        out = score(TIMES, F, POLES)
        self.assertEqual(out["pct_label_shift"], 100.0)
        self.assertEqual(out["labelled"]["F1"]["median_signed_err_hz"], -300.0)
        for k in range(1, 5):
            self.assertEqual(out["assigned"][f"F{k}"]["max_abs_err_hz"], 0.0)

    def test_missing_slots_keep_their_denominator(self):
        F = np.tile(POLES, (51, 1))
        F[::2, 3] = 0.0
        out = score(TIMES, F, POLES)
        f4 = out["labelled"]["F4"]
        self.assertEqual(f4["n_eligible"], out["n_frames"])
        self.assertEqual(f4["n"] + f4["n_missing"], out["n_frames"])
        self.assertGreater(f4["n_missing"], 0)
        self.assertEqual(out["pct_label_shift"], 0.0)


class PooledTests(unittest.TestCase):
    def test_pooling_uses_every_frame_not_cell_medians(self):
        a = cell(np.tile([610.0, 1700, 2600, 3500], (51, 1)))
        F = np.tile([600.0, 1700, 2600, 3500], (51, 1))
        F[:20, 0] = 700.0
        b = cell(F)
        got = pooled([a, b], "x", "labelled", "F1")
        errs = np.concatenate([a["x"]["_errors"]["labelled"]["F1"],
                               b["x"]["_errors"]["labelled"]["F1"]])
        self.assertEqual(got["n"], len(errs))
        self.assertEqual(got["median_abs_err_hz"], float(np.median(np.abs(errs))))
        self.assertAlmostEqual(got["rmse_hz"], float(np.sqrt(np.mean(errs ** 2))))
        n_a, n_b = a["x"]["labelled"]["F1"]["n"], b["x"]["labelled"]["F1"]["n"]
        med_a = a["x"]["labelled"]["F1"]["median_abs_err_hz"]
        med_b = b["x"]["labelled"]["F1"]["median_abs_err_hz"]
        self.assertAlmostEqual(got["mean_of_cell_median_abs_err_hz"],
                               (med_a * n_a + med_b * n_b) / (n_a + n_b))

    def test_fifth_formant_pools_only_cells_that_have_one(self):
        four = cell(np.tile(POLES, (51, 1)))
        five = cell(np.tile([*POLES, 4500.0], (51, 1)), [*POLES, 4500.0])
        got = pooled([four, five], "x", "labelled", "F5")
        self.assertEqual(got["n_eligible"], five["x"]["n_frames"])
        self.assertIsNone(pooled([four], "x", "labelled", "F5"))


if __name__ == "__main__":
    unittest.main()
