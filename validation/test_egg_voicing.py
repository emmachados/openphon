"""Reference labels, keep rule and scoring of egg_voicing.py."""
import unittest

import numpy as np

import egg_voicing as ev


def egg_track(f0_hz, t_end=1.0):
    times = np.arange(0.0, t_end, 0.005)
    return times, np.full(len(times), float(f0_hz))


class LabelTests(unittest.TestCase):
    def test_agreeing_disagreeing_and_long_periods(self):
        g = np.array([0.100, 0.110, 0.120, 0.135, 0.145, 0.180])
        times, f0 = egg_track(100)
        t = np.array([0.05, 0.105, 0.125, 0.14, 0.15, 0.2])
        self.assertEqual(list(ev.label_at(g, times, f0, t)), ["U", "V", "X", "V", "U", "U"])

    def test_period_without_egg_f0_is_excluded(self):
        g = np.array([0.1, 0.11, 0.12])
        times, f0 = egg_track(100)
        f0[times >= 0.11] = 0
        self.assertEqual(list(ev.label_at(g, times, f0, [0.105, 0.115])), ["V", "X"])

    def test_agreement_and_keep_rule(self):
        times, f0 = egg_track(100, 2.0)
        g = 0.1 + 0.01 * np.arange(40)
        self.assertEqual(ev.agreement(g, times, f0), (1.0, 39))
        self.assertTrue(ev.kept(g, times, f0, 0.9))
        self.assertFalse(ev.kept(g[:29], times, f0, 0.9))
        bad = g.copy()
        bad[1::4] += 0.002
        share, n = ev.agreement(bad, times, f0)
        self.assertEqual(n, 39)
        self.assertLess(share, 0.9)
        self.assertFalse(ev.kept(bad, times, f0, 0.9))
        self.assertEqual(ev.agreement(g, times, f0, 0.1, 0.2), (1.0, 10))

    def test_transition_distance(self):
        v = np.array([0, 0, 0, 1, 1, 1, 1, 0], bool)
        np.testing.assert_array_equal(ev.transition_distance(v), [2, 1, 0, 0, 1, 1, 0, 0])
        self.assertTrue(np.all(ev.transition_distance(np.ones(4, bool)) > 100))


class ScoreTests(unittest.TestCase):
    def test_counts_on_frames_every_track_covers(self):
        grid = 0.005 + 0.01 * np.arange(6)
        code = np.array(["V", "V", "U", "U", "X", "V"])
        tr = {"a": (grid.copy(), np.array([100, 0, 100, 0, 100, 100.0])),
              "Praat": (grid[:5].copy(), np.array([100, 100, 0, 0, 100.0]))}
        out = ev.score_against(code, grid, tr)
        self.assertEqual((out["n"], out["n_v"], out["n_u"], out["n_x"]), (4, 2, 2, 1))
        self.assertEqual((out["a_miss"], out["a_fa"]), (1, 1))
        self.assertEqual((out["Praat_miss"], out["Praat_fa"]), (0, 0))

    def test_uncovered_values_are_left_out(self):
        code = np.array(["V", "U", "V", "X"])
        out = ev.score_values(code, {"a": np.array([0, 90, np.nan, 100]), "Praat": np.array([100, 0, 100, 100.0])})
        self.assertEqual((out["n"], out["a_miss"], out["a_fa"], out["Praat_miss"]), (2, 1, 1, 0))

    def test_rule_counts_have_the_name_of_their_reading(self):
        row = {}
        ev.rule_scores(row, "rule_vs_pub_measured", np.array(["V", "U", "X", "V"]), np.array(["V", "V", "V", "X"]))
        self.assertEqual([row[f"rule_vs_pub_measured|{k}"] for k in ("n", "ruleU_pubV", "ruleV_pubU", "ruleX")],
                         [2, 1, 0, 1])

    def test_tables_sum_units(self):
        rows = [{"sex": "female", "group": "healthy", "keep90": 1, "keep80": 1, "agree": 0.95,
                 "egg|n": 10, "egg|n_v": 6, "egg|n_u": 4, "egg|n_x": 1, "egg|a_miss": 1, "egg|a_fa": 2,
                 "egg|Praat_miss": 0, "egg|Praat_fa": 1},
                {"sex": "male", "group": "Laryngitis", "keep90": 0, "keep80": 1, "agree": 0.85,
                 "egg|n": 20, "egg|n_v": 10, "egg|n_u": 10, "egg|n_x": 0, "egg|a_miss": 2, "egg|a_fa": 0,
                 "egg|Praat_miss": 1, "egg|Praat_fa": 1},
                {"sex": "male", "group": "healthy", "skip": "length or rate differs"}]
        t = ev.tables("svd_vowel", rows, ["a", "Praat"])
        self.assertEqual((t["units"], t["skipped"], t["kept90"], t["kept80"]), (3, 1, 1, 2))
        all90 = t["egg"]["kept at 90 %"]["all"]
        self.assertEqual((all90["units"], all90["frames"], all90["a"]["misses"]), (1, 10, 1))
        self.assertAlmostEqual(all90["a"]["vde"], 0.3)
        all80 = t["egg"]["kept at 80 %"]["all"]
        self.assertAlmostEqual(all80["a"]["vde"], 5 / 30)
        self.assertEqual(t["egg"]["kept at 80 %"]["pathological"]["units"], 1)
        self.assertNotIn("published", t)


if __name__ == "__main__":
    unittest.main()
