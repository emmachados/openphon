"""Shared-grid sampling must pair frames one to one and report its offset."""

import unittest

import numpy as np

from gridalign import align_tracks, balanced_origin, canonical_grid, sample_onto

STEP = 0.01


def circular_distance(a, b, step=STEP):
    d = abs(a - b) % step
    return min(d, step - d)


class CanonicalGridTests(unittest.TestCase):
    def test_default_grid_is_centred_in_each_hop(self):
        np.testing.assert_allclose(canonical_grid(0.1), 0.005 + STEP * np.arange(10))

    def test_origin_sets_the_phase_of_every_frame(self):
        grid = canonical_grid(0.05, origin_s=0.002)
        np.testing.assert_allclose(grid, [0.002, 0.012, 0.022, 0.032, 0.042])

    def test_recording_shorter_than_the_origin_has_no_frames(self):
        self.assertEqual(len(canonical_grid(0.004)), 0)
        self.assertEqual(len(canonical_grid(0.0)), 0)


class BalancedOriginTests(unittest.TestCase):
    def test_no_methods_fall_back_to_half_a_hop(self):
        self.assertAlmostEqual(balanced_origin([]), STEP / 2)

    def test_single_method_sits_on_the_grid(self):
        self.assertLess(circular_distance(balanced_origin([0.0337]), 0.0037), 1e-12)

    def test_midpoint_of_two_phases(self):
        origin = balanced_origin([0.0, 0.004])
        self.assertAlmostEqual(origin, 0.002)

    def test_phases_half_a_hop_apart_are_displaced_equally(self):
        # openphon's formant frames start at 25 ms, a zero-based tracker at 0;
        # 2.5 ms and 7.5 ms are equally good origins.
        origin = balanced_origin([0.025, 0.0])
        self.assertAlmostEqual(circular_distance(origin, 0.0), 0.0025)
        self.assertAlmostEqual(circular_distance(origin, 0.025), 0.0025)

    def test_methods_sharing_a_phase_count_once(self):
        # voicing_diagnosis.py aligns Praat's F0 and strength on one time base
        origin = balanced_origin([0.002, 0.002, 0.006])
        self.assertAlmostEqual(origin, 0.004)
        origin = balanced_origin([0.0337, 0.0037, 0.0089])
        self.assertAlmostEqual(origin, 0.0013)
        self.assertAlmostEqual(balanced_origin([0.003, 0.003]), 0.003)

    def test_arc_wrapping_round_the_hop_is_the_shorter_one(self):
        origin = balanced_origin([0.009, 0.001])
        self.assertLess(circular_distance(origin, 0.0), 1e-12)

    def test_origin_minimises_the_largest_displacement(self):
        rng = np.random.default_rng(20261028)
        candidates = np.linspace(0.0, STEP, 2001)
        for _ in range(100):
            firsts = rng.uniform(0.0, 0.05, size=rng.integers(1, 6))
            got = balanced_origin(firsts)
            self.assertGreaterEqual(got, 0.0)
            self.assertLess(got, STEP)
            worst = max(circular_distance(got, t) for t in firsts)
            best = min(max(circular_distance(c, t) for t in firsts)
                       for c in candidates)
            self.assertLessEqual(worst, best + STEP / 2000 + 1e-12)


class SampleOntoTests(unittest.TestCase):
    def test_constant_offset_pairs_frames_one_to_one(self):
        grid = canonical_grid(0.2)
        src = 0.008 + STEP * np.arange(19)
        values = np.arange(19, dtype=float)
        sampled, present, offsets = sample_onto(src, values, grid)
        self.assertTrue(present[:19].all())
        self.assertFalse(present[19])
        np.testing.assert_array_equal(sampled[:19], values)
        np.testing.assert_allclose(offsets[:19], 0.003)
        self.assertTrue(np.isnan(offsets[19]))

    def test_half_hop_offset_never_reuses_a_source_frame(self):
        # The tie case: every grid point equidistant from two source frames.
        grid = canonical_grid(1.0)
        src = STEP * np.arange(101)
        sampled, present, offsets = sample_onto(src, np.arange(101.0), grid)
        used = sampled[present]
        self.assertEqual(len(np.unique(used)), len(used))
        self.assertEqual(int(present.sum()), len(grid))
        self.assertTrue(np.all(np.diff(used) == 1))
        np.testing.assert_allclose(offsets[present], 0.005, atol=1e-9)

    def test_track_that_does_not_reach_leaves_frames_absent(self):
        grid = canonical_grid(0.1)
        src = 0.035 + STEP * np.arange(3)
        sampled, present, _ = sample_onto(src, [1.0, 2.0, 3.0], grid)
        np.testing.assert_array_equal(np.flatnonzero(present), [3, 4, 5])
        np.testing.assert_array_equal(sampled[present], [1.0, 2.0, 3.0])
        self.assertTrue(np.all(sampled[~present] == 0))

    def test_offset_beyond_the_limit_is_not_paired(self):
        grid = canonical_grid(0.1)
        src = 0.008 + STEP * np.arange(10)
        _, present, _ = sample_onto(src, np.ones(10), grid, max_offset_s=0.002)
        self.assertFalse(present.any())

    def test_different_steps_are_refused(self):
        grid = canonical_grid(0.1)
        with self.assertRaises(ValueError):
            sample_onto(0.005 * np.arange(20), np.ones(20), grid)

    def test_empty_inputs_return_nothing_present(self):
        grid = canonical_grid(0.1)
        sampled, present, offsets = sample_onto([], [], grid)
        self.assertEqual(len(sampled), len(grid))
        self.assertFalse(present.any())
        self.assertTrue(np.isnan(offsets).all())
        sampled, present, offsets = sample_onto([0.005], [1.0], np.zeros(0))
        self.assertEqual(len(sampled), 0)


class AlignTracksTests(unittest.TestCase):
    def test_two_trackers_share_the_cost_of_alignment(self):
        duration = 0.5
        late = 0.025 + STEP * np.arange(48)
        early = STEP * np.arange(50)
        grid, sampled, present, stats = align_tracks(
            {"late": (late, np.full(48, 1.0)), "early": (early, np.full(50, 2.0))},
            duration)
        self.assertAlmostEqual(circular_distance(grid[0], 0.0), 0.0025)
        self.assertEqual(stats["late"]["max_offset_ms"], 2.5)
        self.assertEqual(stats["early"]["max_offset_ms"], 2.5)
        self.assertEqual(stats["late"]["n_src"], 48)
        self.assertEqual(stats["early"]["n_present"], int(present["early"].sum()))
        self.assertTrue(np.all(sampled["late"][present["late"]] == 1.0))
        self.assertEqual(set(sampled), {"late", "early"})

    def test_empty_track_reports_nan_offsets(self):
        _, _, present, stats = align_tracks(
            {"none": (np.zeros(0), np.zeros(0)),
             "some": (0.005 + STEP * np.arange(10), np.ones(10))}, 0.1)
        self.assertEqual(stats["none"]["n_present"], 0)
        self.assertTrue(np.isnan(stats["none"]["median_offset_ms"]))
        self.assertEqual(stats["some"]["n_present"], 10)
        self.assertFalse(present["none"].any())


if __name__ == "__main__":
    unittest.main()
