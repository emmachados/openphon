"""Voicing-disagreement classification used by voicing_diagnosis.py."""

import unittest

import numpy as np

from voicing_diagnosis import boundary_distance, run_context, summarise, transitions


def frame(cls, level=-5.0, bdist=3, strength=0.5, context=""):
    return {"class": cls, "level_db": level, "boundary_distance": bdist,
            "praat_strength": strength, "context": context}


class TransitionTests(unittest.TestCase):
    def test_indices_where_the_decision_changes(self):
        np.testing.assert_array_equal(transitions(np.array([0, 0, 1, 1, 0])), [2, 4])
        self.assertEqual(len(transitions(np.array([1, 1, 1]))), 0)

    def test_distance_to_the_nearest_frame_beside_a_transition(self):
        op = np.array([0, 0, 1, 1, 1, 0, 0, 0], dtype=bool)
        # Frames 1, 2, 4 and 5 sit on either side of a transition.
        np.testing.assert_array_equal(boundary_distance(op, op), [1, 0, 0, 1, 0, 0, 1, 2])

    def test_transitions_of_either_tracker_count(self):
        op = np.array([0, 0, 0, 0, 1, 1], dtype=bool)
        pr = np.array([1, 1, 0, 0, 0, 0], dtype=bool)
        np.testing.assert_array_equal(boundary_distance(op, pr), [1, 0, 0, 0, 0, 1])

    def test_no_transition_means_every_frame_is_far(self):
        v = np.ones(5, dtype=bool)
        np.testing.assert_array_equal(boundary_distance(v, v), np.full(5, 5))


class RunContextTests(unittest.TestCase):
    def test_runs_touching_the_other_tracker_are_extensions(self):
        only = np.array([0, 1, 1, 0, 0, 1, 0, 1], dtype=bool)
        other = np.array([1, 0, 0, 0, 0, 0, 0, 0], dtype=bool)
        labels, lengths = run_context(only, other)
        self.assertEqual(list(labels),
                         ["", "extension", "extension", "", "", "island", "", "island"])
        self.assertEqual(lengths, [2, 1, 1])

    def test_run_ending_before_a_voiced_frame_is_an_extension(self):
        labels, lengths = run_context(np.array([1, 1, 0], dtype=bool),
                                      np.array([0, 0, 1], dtype=bool))
        self.assertEqual(list(labels), ["extension", "extension", ""])
        self.assertEqual(lengths, [2])


class SummariseTests(unittest.TestCase):
    def test_counts_bins_and_agreement(self):
        frames = ([frame("both_voiced")] * 6 + [frame("both_unvoiced", level=-45)] * 2
                  + [frame("openphon_only", level=-35, bdist=0, strength=0.2,
                           context="extension"),
                     frame("openphon_only", level=-25, bdist=6, strength=0.4,
                           context="island")]
                  + [frame("praat_only", level=-15, bdist=1, context="island")])
        out = summarise(frames)
        self.assertEqual(out["frames"], 11)
        self.assertEqual((out["both_voiced"], out["both_unvoiced"],
                          out["openphon_only"], out["praat_only"]), (6, 2, 2, 1))
        self.assertAlmostEqual(out["agreement_pct"], 100 * 8 / 11)
        op = out["openphon_only_detail"]
        self.assertEqual(op["by_boundary_distance"], {"0": 1, "1": 0, "2-4": 0, ">=5": 1})
        self.assertEqual(op["by_level_db"]["-40..-30"], 1)
        self.assertEqual(op["by_level_db"]["-30..-20"], 1)
        self.assertEqual(op["by_context"], {"extension": 1, "island": 1})
        self.assertEqual(op["praat_strength_quartiles"], [0.25, 0.3, 0.35])
        pr = out["praat_only_detail"]
        self.assertEqual(pr["by_boundary_distance"]["1"], 1)
        self.assertNotIn("praat_strength_quartiles", pr)
        self.assertEqual(out["both_unvoiced_by_level_db"]["-inf..-40"], 2)
        self.assertEqual(out["both_voiced_by_level_db"]["-10..0.1"], 6)

    def test_level_bins_cover_every_frame_up_to_full_scale(self):
        levels = [-80.0, -40.0, -30.0, -20.0, -10.0, 0.0]
        out = summarise([frame("praat_only", level=x) for x in levels])
        self.assertEqual(sum(out["praat_only_detail"]["by_level_db"].values()), len(levels))

    def test_no_openphon_only_frames(self):
        out = summarise([frame("both_voiced")])
        self.assertEqual(out["openphon_only_detail"]["praat_strength_quartiles"], [])
        self.assertEqual(out["agreement_pct"], 100.0)


if __name__ == "__main__":
    unittest.main()
