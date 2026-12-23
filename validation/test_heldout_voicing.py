"""Manifest, archive reading, reference and statistics of heldout_voicing.py."""
import importlib.util
import json
import unittest
import zlib
from unittest.mock import patch

import numpy as np

import heldout_voicing as hv
import pitch_corpora as pc
from test_reference_position import SR, closure_times, pulses

HAVE_SCIPY = importlib.util.find_spec("scipy") is not None


class ManifestTests(unittest.TestCase):
    def test_every_recording_has_its_source_licence_and_checksums(self):
        m = json.loads(hv.MANIFEST.read_text())
        rows = m["recordings"]
        self.assertEqual({c: sum(r["corpus"] == c for r in rows) for c in m["corpora"]},
                         {"flombard": 606, "mocha": 353, "arctic": 180, "svd": 296})
        self.assertEqual(len({(r["corpus"], r["id"]) for r in rows}), len(rows))
        self.assertEqual(len({(r["corpus"], r["speaker"]) for r in rows}), 274)
        for r in rows:
            for key in ("sha256", "egg_sha256"):
                self.assertRegex(r[key], r"^[0-9a-f]{64}$")
            self.assertIn(r["sex"], ("female", "male"))
            self.assertEqual("member" in r, r["corpus"] in ("flombard", "arctic"))
        for c in m["corpora"].values():
            self.assertTrue(c["licence"] and c["url"] and c["check"])
        self.assertEqual(set(m["corpora"]["mocha"]["archives"]), {r["speaker"] for r in rows if r["corpus"] == "mocha"})
        listed = {str(p["session"]) for p in pc.heldout_selection()["pairs"] if p["kind"] == "sentence"}
        self.assertLessEqual({r["id"] for r in rows if r["corpus"] == "svd"}, listed)


class ArchiveTests(unittest.TestCase):
    def test_a_member_split_between_two_parts_is_joined_and_checked(self):
        content = bytes(range(256)) * 8
        packer = zlib.compressobj(wbits=-15)
        packed = packer.compress(content) + packer.flush()
        header = bytes(26) + (3).to_bytes(2, "little") + (2).to_bytes(2, "little") + b"a.w" + b"xx"
        archive = b"before" + header + packed + b"after" * 200
        parts = [{"url": "one", "bytes": 60}, {"url": "two", "bytes": len(archive) - 60}]
        store = {"one": archive[:60], "two": archive[60:]}
        with patch.object(pc, "get", lambda url, a, b, _: (store[url][a:b + 1], None)):
            data = hv.joined(parts, 6, len(packed) + hv.LOCAL_HEADER)
        member = [6, 8, len(packed), len(content), f"{zlib.crc32(content):08x}"]
        self.assertEqual(hv.unpack(data, member), content)
        with self.assertRaisesRegex(ValueError, "CRC-32"):
            hv.unpack(data, [*member[:4], "00000000"])

    def test_sphere_samples_in_both_byte_orders(self):
        for order, name in (("<i2", "01"), (">i2", "10")):
            head = f"NIST_1A\n   1024\nsample_rate -i 16000\nsample_byte_format -s2 {name}\nend_head\n".encode()
            x, sr = hv.sphere(head.ljust(1024) + np.array([1, -2, 300], order).tobytes())
            self.assertEqual((x.tolist(), sr), ([1, -2, 300], 16000))


@unittest.skipUnless(HAVE_SCIPY, "needs SciPy")
class ReferenceTests(unittest.TestCase):
    def test_strong_closures_are_voiced_weak_ones_uncertain_and_silence_unvoiced(self):
        times = closure_times(4.0)
        strong = times[times < 2.0]
        weak = times[(times > 2.2) & (times < 3.2)]
        c = hv.Closures(pulses(strong, 5.0, 0.002) + 0.055 * pulses(weak, 5.0, 0.002), SR)
        code = c.code(np.array([0.5, 1.5, 2.1, 2.7, 4.0]))
        self.assertEqual("".join(code), "VVUXU")

    def test_quality_counts_closures_and_uncertain_frames(self):
        q = hv.Closures(pulses(closure_times(4.0), 5.0, 0.002), SR).quality(5.0)
        self.assertGreater(q["closures"], 500)
        self.assertEqual((q["irregular"], q["uncertain"]), (0.0, 0.0))
        self.assertTrue(hv.usable(q))
        for key, value in (("closures", 29), ("noise", 0.16), ("irregular", 0.16), ("uncertain", 0.11)):
            self.assertFalse(hv.usable({**q, key: value}))


class ScoreTests(unittest.TestCase):
    def test_counts_of_voicing_and_gross_errors(self):
        code = np.array(["V", "V", "V", "U", "U", "V"])
        f_ref = np.array([100, 100, 100, 0, 0, 0.0])
        self.assertEqual(hv.counts(code, f_ref, np.array([119, 121, 0, 90, 0, 80.0])), [1, 1, 6, 1, 2])

    def test_delay_by_speaker_and_by_sex_in_the_clinic_corpus(self):
        rows = [{"corpus": "svd", "speaker": s, "sex": x} for s, x in (("1", "female"), ("2", "female"), ("3", "male"))]
        rows.append({"corpus": "arctic", "speaker": "slt", "sex": "female"})
        measured = [{"z": np.exp(2j * np.pi * p), "f0": f} for p, f in ((0.1, 200), (0.3, 200), (0.1, 100), (0.05, 250))]
        d = hv.delays(rows, measured)
        self.assertEqual(set(d), {("svd", "female"), ("svd", "male"), ("arctic", "slt")})
        self.assertAlmostEqual(d["svd", "female"][0], 0.2 / 200)
        self.assertAlmostEqual(d["svd", "male"][0], 0.1 / 100)

    def test_lateness_is_the_half_difference_of_the_periods(self):
        self.assertAlmostEqual(hv.lateness(75), 0.0)
        self.assertAlmostEqual(hv.lateness(200), (1 / 75 - 1 / 200) / 2)

    def test_means_give_speakers_and_strata_equal_weight(self):
        rows = [{"corpus": "a", "speaker": s} for s in ("1", "1", "2")] + [{"corpus": "b", "speaker": "1"}]
        scores = [{"x": s} for s in ([1, 0, 100, 1, 50], [1, 2, 100, 0, 50], [0, 10, 100, 0, 0], [5, 0, 10, 1, 4])]
        r = hv.speaker_rates(rows, scores, "x", ["a"])
        self.assertEqual(r["a", "1"], (2.0, 1.0))
        self.assertEqual(r["a", "2"][0], 10.0)
        self.assertTrue(np.isnan(r["a", "2"][1]))
        self.assertNotIn(("b", "1"), r)

    def test_a_constant_difference_has_bounds_equal_to_it(self):
        rates = {s: {"new": {i: (v - 0.5, 1.0) for i, v in enumerate(e)}, "old": {i: (v, 1.0) for i, v in enumerate(e)}}
                 for s, e in (("one", (5, 7, 9)), ("two", (1, 2)))}
        got = hv.compare(rates, ["one", "two"], [("new", "old")], samples=50)["new - old"]
        for row in got["voicing_error"].values():
            np.testing.assert_allclose(list(row.values()), -0.5)
        self.assertEqual(got["gross_f0_error"]["mean"], {"points": 0.0, "lower_95": 0.0, "upper_95": 0.0})


if __name__ == "__main__":
    unittest.main()
