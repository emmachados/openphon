"""The speaker partition must be deterministic, disjoint and stable under growth."""

import contextlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import split
from split import corpus_of, half_for, load_assignment, partition, speaker_of

HERE = Path(__file__).parent


def stems_for(speakers, per_speaker=2):
    return [f"{s}_{i:02d}" for s in speakers for i in range(1, per_speaker + 1)]


class StemTests(unittest.TestCase):
    def test_speaker_and_corpus_from_each_stem_pattern(self):
        cases = {
            "cp04_07": ("cp04", "ciempiess_light"),
            "cv12_02": ("cv12", "common_voice_es"),
            "sp3_002": ("sp3", "spontaneous"),
            "sp3_short": ("sp3", "spontaneous"),
            "sp3_long": ("sp3", "spontaneous"),
        }
        for stem, (speaker, corpus) in cases.items():
            self.assertEqual(speaker_of(stem), speaker, stem)
            self.assertEqual(corpus_of(stem), corpus, stem)

    def test_unrecognised_stems(self):
        for stem in ("male_a_110", "cp04", "cp04_07.wav", "xcp04_07", "sp3_medium",
                     "CP04_07", "cp04_x"):
            self.assertIsNone(speaker_of(stem), stem)
            self.assertIsNone(corpus_of(stem), stem)
            self.assertIsNone(half_for(stem, {"cp04": "calib"}), stem)


class PartitionTests(unittest.TestCase):
    def test_reproduces_the_committed_public_partition(self):
        committed = json.loads((HERE / "partition_public.json").read_text())
        self.assertEqual(partition(stems_for(committed)), committed)

    def test_every_recording_of_a_speaker_lands_in_one_half(self):
        stems = stems_for(["cp01", "cp02", "cv01", "cv02"], per_speaker=5)
        assignment = partition(stems)
        self.assertEqual(set(assignment), {"cp01", "cp02", "cv01", "cv02"})
        for stem in stems:
            self.assertEqual(half_for(stem, assignment), assignment[speaker_of(stem)])

    def test_hashbit_is_stable_under_growth(self):
        small = [f"cp{i:02d}" for i in range(1, 41)]
        grown = small + [f"cp{i:02d}" for i in range(41, 121)] + ["cv01", "cv02"]
        before = partition(stems_for(small))
        after = partition(stems_for(grown))
        self.assertEqual({s: after[s] for s in small}, before)
        self.assertEqual(partition(stems_for(reversed(grown))), after)

    def test_alternate_balances_each_corpus_exactly(self):
        speakers = [f"cp{i:02d}" for i in range(1, 12)] + [f"cv{i:02d}" for i in range(1, 8)]
        assignment = partition(stems_for(speakers), rule="alternate")
        for prefix in ("cp", "cv"):
            halves = [v for k, v in assignment.items() if k.startswith(prefix)]
            self.assertLessEqual(abs(halves.count("calib") - halves.count("eval")), 1)

    def test_alternate_is_not_stable_under_growth(self):
        small = [f"cp{i:02d}" for i in range(1, 41)]
        grown = [f"cp{i:02d}" for i in range(1, 121)]
        before = partition(stems_for(small), rule="alternate")
        after = partition(stems_for(grown), rule="alternate")
        self.assertTrue(any(after[s] != before[s] for s in small))

    def test_unknown_rule_is_refused(self):
        with self.assertRaises(ValueError):
            partition(["cp01_01"], rule="random")

    def test_unrecognised_stems_are_left_out(self):
        self.assertEqual(partition(["male_a_110", "whisper_a"]), {})


class CommandLineTests(unittest.TestCase):
    def run_main(self, *argv):
        out = io.StringIO()
        with patch.object(sys, "argv", ["split.py", *argv]), contextlib.redirect_stdout(out):
            code = split.main()
        return code, out.getvalue()

    def test_save_and_compare_against_an_earlier_partition(self):
        with tempfile.TemporaryDirectory() as tmp:
            tier = Path(tmp) / "tier"
            tier.mkdir()
            for stem in stems_for(["cp01", "cp02", "cp03"]):
                (tier / f"{stem}.wav").write_bytes(b"")
            saved = Path(tmp) / "before.json"
            code, out = self.run_main("--dir", str(tier), "--quiet", "--save", str(saved))
            self.assertEqual(code, 0)
            self.assertEqual(json.loads(saved.read_text()),
                             load_assignment(tier)[0])
            (tier / "cp04_01.wav").write_bytes(b"")
            code, out = self.run_main("--dir", str(tier), "--quiet", "--against", str(saved))
            self.assertEqual(code, 0)
            self.assertIn("3 speakers before, 4 after (1 added, 0 dropped)", out)
            self.assertIn("3 kept their half, 0 moved", out)

    def test_empty_directory_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            code, out = self.run_main("--dir", tmp)
        self.assertEqual(code, 1)
        self.assertIn("no recordings", out)


if __name__ == "__main__":
    unittest.main()
