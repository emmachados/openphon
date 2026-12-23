"""A file beyond its limit fails the voice-quality gate even when the mean passes."""

import unittest

from voice_quality_check import CASES, gates


def rows(hnr=0.0, jitter=0.0, shimmer=0.0, f0=0.0, case="vq_shim05_150"):
    """Every case at Praat's values, except `case`, off by the given amounts."""
    praat = (25.0, 0.01, 0.05, 150.0)
    off = tuple(p + d for p, d in zip(praat, (hnr, jitter, shimmer, f0)))
    return [(name, j, s, off if name == case else praat, praat)
            for name, _, j, s in CASES]


class VoiceQualityGateTests(unittest.TestCase):
    def failures(self, **kwargs):
        return [(label, files) for label, _, _, passed, files in gates(rows(**kwargs))
                if not passed]

    def test_agreement_passes(self):
        self.assertEqual(self.failures(), [])

    def test_one_file_beyond_its_limit_fails_and_is_named(self):
        for off in ({"hnr": 7.2}, {"hnr": -7.2}, {"jitter": 0.004}, {"shimmer": 0.02},
                    {"f0": 3.0}):
            with self.subTest(off):
                failed = self.failures(**off)
                self.assertEqual(len(failed), 1)
                self.assertIn("each file", failed[0][0])
                self.assertEqual(failed[0][1], ["vq_shim05_150"])

    def test_an_undefined_value_fails(self):
        self.assertTrue(self.failures(hnr=float("nan")))

    def test_exempt_conditions_have_no_hnr_limit(self):
        self.assertEqual(self.failures(hnr=20.0, case="vq_clean_150"), [])


if __name__ == "__main__":
    unittest.main()
