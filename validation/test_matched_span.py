"""Matched spans, and the jitter definition of each source."""

import importlib.util
import tempfile
import unittest
from pathlib import Path

import numpy as np
import parselmouth
from parselmouth.praat import call

import matched_span as ms

HAVE_SCIPY = importlib.util.find_spec("scipy") is not None
if HAVE_SCIPY:
    import egg_check as ec


def times_from(periods, start=0.1):
    return start + np.concatenate([[0.0], np.cumsum(periods)])


def perturbed(n, period, sd, rng):
    return period * (1 + sd * rng.standard_normal(n))


class SpanTests(unittest.TestCase):
    def test_points_span_joins_usable_periods_and_stops_at_a_gap(self):
        t = times_from([0.01, 0.01, 0.05, 0.01, 0.01])
        span = ms.points_span(t)
        self.assertEqual(len(span), 2)
        np.testing.assert_allclose(span[0], (t[0], t[2]))
        np.testing.assert_allclose(span[1], (t[3], t[5]))

    def test_points_span_leaves_out_periods_below_the_floor(self):
        t = times_from([0.01, 0.00005, 0.01])
        span = ms.points_span(t)
        self.assertEqual(len(span), 2)

    def test_trains_span_is_first_to_last_pulse_of_each_train(self):
        trains = [np.array([0.1, 0.11, 0.12]), np.array([0.5]), np.array([0.6, 0.61])]
        self.assertEqual(ms.trains_span(trains), [(0.1, 0.12), (0.6, 0.61)])

    def test_intersection_keeps_only_common_time(self):
        a = [(0.0, 1.0), (2.0, 3.0)]
        b = [(0.5, 2.5)]
        self.assertEqual(ms.intersect(a, b), [(0.5, 1.0), (2.0, 2.5)])
        self.assertEqual(ms.intersect(a, [(1.0, 2.0)]), [])
        self.assertEqual(ms.matched(a, b, [(0.0, 0.7)]), [(0.5, 0.7)])

    def test_a_period_belongs_only_when_wholly_inside_one_interval(self):
        span = [(0.0, 1.0), (1.0 + 1e-3, 2.0)]
        inside = ms.inside([0.2, 0.95, 1.5, 1.9], [0.3, 1.05, 1.6, 2.0], span)
        self.assertEqual(list(inside), [True, False, True, True])
        self.assertFalse(ms.inside([0.0], [0.1], []).any())


class JitterTests(unittest.TestCase):
    def setUp(self):
        self.rng = np.random.default_rng(3)

    @unittest.skipUnless(HAVE_SCIPY, "needs SciPy")
    def test_reference_jitter_on_the_full_span_is_egg_checks(self):
        for _ in range(20):
            p = np.concatenate([perturbed(40, 0.008, 0.03, self.rng), [0.06],
                                perturbed(30, 0.005, 0.05, self.rng), [0.00005],
                                perturbed(20, 0.009, 0.2, self.rng)])
            t = times_from(p)
            self.assertAlmostEqual(ms.reference_jitter(t), ec.jitter_from_times(t), places=15)

    def test_praat_rule_reproduces_get_jitter(self):
        for k in range(20):
            p = np.concatenate([perturbed(30, 0.008, 0.04, self.rng), [0.05],
                                perturbed(25, 0.006, 0.15, self.rng), [0.0011],
                                perturbed(15, 0.01, 0.02, self.rng)])
            t = times_from(p)
            pp = call("Create empty PointProcess", "pp", 0, t[-1] + 0.1)
            for x in t:
                call(pp, "Add point", float(x))
            praat = call(pp, "Get jitter (local)", 0, 0, 1e-4, 0.02, 1.3)
            self.assertAlmostEqual(ms.praat_jitter(t), praat, places=12, msg=f"sequence {k}")

    def test_praat_rule_counts_an_end_period_that_fails_its_only_neighbour(self):
        t = times_from([0.010, 0.010, 0.010, 0.002])
        # Pairs: |0.010-0.010| twice; mean period counts all four periods.
        self.assertAlmostEqual(ms.praat_jitter(t), 0.0 / (0.032 / 4))
        t = times_from([0.010, 0.011, 0.010, 0.002, 0.010])
        # 0.002 fails both neighbours and is left out of the mean period.
        expected = (0.001 + 0.001) / 2 / ((0.010 + 0.011 + 0.010 + 0.010) / 4)
        self.assertAlmostEqual(ms.praat_jitter(t), expected)

    def test_openphon_jitter_follows_voice_reports_definition(self):
        trains = [times_from([0.010, 0.011, 0.010]), times_from([0.005, 0.0055, 0.008], start=1.0)]
        # Pairs within the 1.3 factor: (0.010, 0.011), (0.011, 0.010), (0.005,
        # 0.0055). Every period enters the mean.
        expected = (0.001 + 0.001 + 0.0005) / 3 / ((0.010 + 0.011 + 0.010 + 0.005 + 0.0055 + 0.008) / 6)
        self.assertAlmostEqual(ms.openphon_jitter(trains), expected)

    def test_no_pair_means_no_jitter(self):
        self.assertIsNone(ms.openphon_jitter([times_from([0.01])]))
        self.assertIsNone(ms.reference_jitter(times_from([0.01, 0.05])))
        self.assertIsNone(ms.praat_jitter(times_from([0.01])))


class MatchedSpanTests(unittest.TestCase):
    def test_restriction_keeps_pairs_wholly_inside_and_leaves_the_rest(self):
        p = [0.010, 0.011, 0.010, 0.014, 0.010, 0.011]
        t = times_from(p)
        span = [(t[0], t[3])]
        # Inside: the first three periods and their two pairs only.
        expected = (0.001 + 0.001) / 2 / ((0.010 + 0.011 + 0.010) / 3)
        self.assertAlmostEqual(ms.reference_jitter(t, span), expected)
        self.assertAlmostEqual(ms.openphon_jitter([t], span), expected)
        self.assertAlmostEqual(ms.praat_jitter(t, span), expected)
        self.assertEqual(ms.points_kept(t, span), (3, 6))
        self.assertEqual(ms.trains_kept([t], span), (3, 6))

    def test_a_period_left_out_splits_the_sequence(self):
        p = [0.010, 0.011, 0.012, 0.0105, 0.0115]
        t = times_from(p)
        span = [(t[0], t[2]), (t[3], t[5])]
        # The third period is outside: the second and fourth are not a pair.
        expected = (0.001 + 0.001) / 2 / ((0.010 + 0.011 + 0.0105 + 0.0115) / 4)
        self.assertAlmostEqual(ms.openphon_jitter([t], span), expected)
        self.assertAlmostEqual(ms.reference_jitter(t, span), expected)
        self.assertAlmostEqual(ms.praat_jitter(t, span), expected)

    def test_unit_intersects_every_source(self):
        ref = times_from([0.010] * 50, start=0.10)
        praat = times_from([0.010] * 50, start=0.15)
        trains = {"a": [times_from([0.010] * 50, start=0.20)], "b": [times_from([0.010] * 20, start=0.30)]}
        u = ms.unit(ref, praat, trains)
        self.assertAlmostEqual(u["span_s"], 0.20, places=9)
        self.assertEqual(u["kept"]["b"], (20, 20))
        self.assertEqual(u["kept"]["ref"][1], 50)
        self.assertEqual(u["kept"]["ref"][0], 20)
        self.assertAlmostEqual(u["praat_full"], ms.praat_jitter(praat))
        for k in ("ref", "Praat", "a", "b"):
            self.assertAlmostEqual(u[k], 0.0, places=9)

    def test_pulses_are_read_by_train(self):
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "p.csv"
            f.write_text("train,time_s\n0,0.100\n0,0.110\n1,0.500\n1,0.510\n1,0.520\n")
            trains = ms.read_pulses(f)
        self.assertEqual([len(t) for t in trains], [2, 3])
        self.assertAlmostEqual(trains[1][2], 0.52)


if __name__ == "__main__":
    unittest.main()
