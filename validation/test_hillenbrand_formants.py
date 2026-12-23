"""Capture rule, reference readers, sampling and scoring of hillenbrand_formants.py."""
import json
from pathlib import Path
import re
import tempfile
import unittest

import numpy as np

import hillenbrand_formants as hb


def row(f, ref, group="men", vowel="iy", point="ss", token="m01iy", found=1, off=0, tie=0):
    return {"token": token, "group": group, "vowel": vowel, "point": point, "frame_found": found,
            "offset_us": off, "tie": tie, "f": list(f) + [0.0] * (5 - len(f)), "ref": list(ref)}


class CaptureTests(unittest.TestCase):
    def test_latest_status_200_capture_from_2006(self):
        recs = [{"timestamp": "20031117070810", "statuscode": "200"},
                {"timestamp": "20221010144700", "statuscode": "200"},
                {"timestamp": "20250206000000", "statuscode": "302"},
                {"timestamp": "20060917233923", "statuscode": "200"}]
        self.assertEqual(hb.pick_capture(recs)["timestamp"], "20221010144700")
        self.assertIsNone(hb.pick_capture(recs[:1]))

    def test_cdx_digest_and_notice(self):
        self.assertEqual(hb.cdx_digest(b""), "3I42H3S6NNFQ2MSVX7XZKYAYSCX5QBYJ")
        self.assertTrue(hb.has_notice(b"****\n(c) 1995 James Hillenbrand. This data file is not for public\n"
                                      b"distribution and should not be used without written permission\n"))
        self.assertFalse(hb.has_notice(b"(c) 1995 James Hillenbrand\n\nFilenames:\n"))

    def test_manifest_uses_pinned_2006_or_later_captures(self):
        d = json.loads(hb.MANIFEST.read_text())
        self.assertEqual([f["path"] for f in d["files"]], list(hb.FILES))
        for f in d["files"]:
            self.assertGreaterEqual(f["timestamp"], hb.FIRST_TIMESTAMP)
            self.assertEqual(f["wayback_url"], f"https://web.archive.org/web/{f['timestamp']}id_/{f['original_url']}")
            self.assertRegex(f["sha256"], r"^[0-9a-f]{64}$")
            self.assertIn([f["timestamp"], f["cdx_digest"]], f["captures_200"])
        self.assertIn("No licence", d["licence"])
        self.assertIn("not for public distribution", d["licence"])


class ReferenceTests(unittest.TestCase):
    def test_vowdata_timedata_and_point_times(self):
        with tempfile.TemporaryDirectory() as tmp:
            v, t = Path(tmp) / "vowdata.dat", Path(tmp) / "timedata.dat"
            v.write_text("(c) 1995 James Hillenbrand\nFilenames:\n"
                         "m01ae  323 174  663 2012 2659 3486  588 1952 2601  657 1950 2564  637 1894 2468\n"
                         "w02iy  250 230  0 2900 3400 4100  400 2800 0  410 2850 3300  420 2860 3310\n")
            t.write_text("File   Start    End   Center1  Center2\nm01ae  177.3   500.4   304.0    297.0\n")
            vd = hb.read_vowdata(v)
            self.assertEqual(vd["m01ae"]["ss"], [663, 2012, 2659])
            self.assertEqual(vd["m01ae"]["p80"], [637, 1894, 2468])
            self.assertEqual(vd["w02iy"]["ss"][0], 0.0)
            self.assertEqual(vd["w02iy"]["p20"], [400, 2800, 0.0])
            td = hb.read_timedata(t)
            self.assertEqual(td["m01ae"], (177.3, 500.4, 304.0, 297.0))
            p = hb.point_times(td["m01ae"])
            self.assertAlmostEqual(p["ss"], 0.304)
            self.assertAlmostEqual(p["p20"], (177.3 + 0.2 * 323.1) / 1000)
            self.assertAlmostEqual(p["p80"], (177.3 + 0.8 * 323.1) / 1000)
        self.assertEqual(hb.token_meta("g12uh"), {"group": "girls", "speaker": "g12", "vowel": "uh"})


class SamplingTests(unittest.TestCase):
    def test_nearest_frame_ties_and_limit(self):
        t = np.array([0.025, 0.035, 0.045])
        self.assertEqual(hb.nearest(t, 0.036), (1, -1000, 0))
        self.assertEqual(hb.nearest(t, 0.030), (0, -5000, 1))
        idx, off, _ = hb.nearest(t, 0.0601)
        self.assertIsNone(idx)
        self.assertEqual(off, -15100)


class TrackTests(unittest.TestCase):
    def test_options_of_builds_with_the_filter_off_or_on_by_default(self):
        self.assertEqual(hb.track_options("formants [--bandwidth-filter] [--raw]"),
                         {"unfiltered": [], "filtered": ["--bandwidth-filter"]})
        self.assertEqual(hb.track_options("formants [--raw]"), {"unfiltered": ["--raw"], "filtered": []})
        with self.assertRaises(ValueError):
            hb.track_options("formants [--ceiling HZ]")

    def test_a_filter_that_changes_nothing_is_an_error(self):
        rows = [{**row((300, 1200, 2300), (300, 2300, 3000)), "tool": f"new_{kind}"} for kind in hb.TRACKS]
        with self.assertRaisesRegex(ValueError, "new"):
            hb.check_filter(rows, ["new"])
        rows[1]["f"] = [300.0, 2300.0, 0.0, 0.0, 0.0]
        hb.check_filter(rows, ["new"])


class ScoreTests(unittest.TestCase):
    def test_slot_counts_and_errors(self):
        ref = np.array([500, 500, 0, 500, 500.0])
        val = np.array([510, 0, 300, 450, 0.0])
        found = np.array([1, 1, 1, 1, 0])
        s = hb.slot_stats(ref, val, found)
        self.assertEqual((s["n_slots"], s["n_ref_missing"], s["n_ref_present"]), (5, 1, 4))
        self.assertEqual((s["n_tool_missing"], s["n_tool_no_frame"], s["n_paired"]), (2, 1, 2))
        self.assertAlmostEqual(s["median_abs_hz"], 30.0)
        self.assertAlmostEqual(s["signed_median_hz"], -20.0)
        self.assertAlmostEqual(s["max_abs_pct"], 10.0)
        self.assertIsNone(hb.slot_stats(ref[2:3], val[2:3], found[2:3])["p95_abs_hz"])

    def test_matches_needs_the_nearest_reference(self):
        R = {1: np.array([500.0]), 2: np.array([560.0]), 3: np.array([2500.0])}
        self.assertTrue(hb.within(np.array([570.0]), R[1])[0])
        self.assertFalse(hb.matches(np.array([570.0]), 1, R)[0])
        self.assertTrue(hb.matches(np.array([570.0]), 2, R)[0])

    def patterns_of(self, f, ref):
        a = hb.arrays([row(f, ref)])
        return {k for k, m in hb.patterns(a["F"], a["R"]).items() if m[0]}

    def test_named_patterns(self):
        ref = (300, 2300, 3000)
        self.assertEqual(self.patterns_of((300, 1200, 2300, 3000), ref), {"extra_pole_between_F1_F2"})
        self.assertEqual(self.patterns_of((300, 3000, 3500), ref), {"F2_not_reported_toolF2_at_refF3"})
        self.assertEqual(self.patterns_of((150, 300, 2300, 3000), ref), {"extra_pole_below_F1"})
        self.assertEqual(self.patterns_of((300, 1500, 2100, 3000), (300, 1500, 3000)), {"extra_pole_between_F2_F3"})
        self.assertEqual(self.patterns_of((800, 3000), ref), {"F1F2_single_pole_between_toolF2_at_refF3"})
        self.assertEqual(self.patterns_of((2300, 3000), ref), {"F1_not_reported_toolF1_at_refF2"})
        self.assertEqual(self.patterns_of((300, 2300, 3000), ref), set())

    def test_slot_categories(self):
        ref = (300, 2300, 3000)
        rows = [row((300, 2300, 3000), ref), row((300, 3000, 3500), ref), row((300, 1200, 2300), ref),
                row((300, 2300), ref), row((300, 1700, 4500), ref), row((300, 2300, 0), (300, 2300, 0)),
                row((2300, 2900, 3000), ref), row((300, 3000, 0), ref)]
        a = hb.arrays(rows)
        self.assertEqual(list(hb.slot_categories(a["F"], a["R"], 2)),
                         ["ok", "gross_no_slot_within_tol", "value_in_higher_slot", "ok", "gross_no_slot_within_tol",
                          "ok", "value_in_lower_slot", "gross_no_slot_within_tol"])
        self.assertEqual(list(hb.slot_categories(a["F"], a["R"], 3)),
                         ["ok", "value_in_lower_slot", "gross_no_slot_within_tol", "missing_not_found",
                          "gross_no_slot_within_tol", "ref_missing", "ok", "missing_value_in_lower_slot"])

    def test_score_tables(self):
        ref = (300, 2300, 3000)
        rows = [row((300, 2300, 3000), ref, point=p) for p in hb.POINTS]
        rows += [row((310, 3000), ref, group="girls", token="g01iy", point=p) for p in hb.POINTS[:3]]
        rows.append(row((), ref, group="girls", token="g01iy", point="p80", found=0, off=6000))
        s = hb.score(rows)
        e = s["errors"]["all"]["all4"]
        self.assertEqual(e[3]["n_ref_present"], 8)
        self.assertEqual(e[3]["n_tool_missing"], 4)
        self.assertEqual(e[3]["n_tool_no_frame"], 1)
        self.assertEqual(s["errors"]["girls"]["p20"][1]["n_paired"], 1)
        lab = s["labelling"]["girls"]
        self.assertEqual(lab["n_points"], 4)
        self.assertEqual(lab["patterns"]["F2_not_reported_toolF2_at_refF3"], 3)
        self.assertEqual(lab["slots"][2]["value_in_lower_slot"], 0)
        self.assertEqual(lab["slots"][3]["missing_value_in_lower_slot"], 3)
        n = s["nothing_returned"]
        self.assertEqual((n["girls"]["n_points_no_formant"], n["girls"]["n_points_no_frame"]), (1, 1))
        self.assertEqual((n["all"]["n_tokens"], n["all"]["n_tokens_nothing_at_all_4_points"]), (2, 0))
        self.assertEqual(s["offsets"]["max_abs_offset_ms"], 6.0)
        self.assertEqual(set(s["by_vowel"]["men"]), set(hb.VOWELS))


class FileNameTests(unittest.TestCase):
    def test_token_pattern(self):
        self.assertTrue(re.fullmatch(r"[mwbg]\d\d[a-z]{2}\.wav", "b29aw.wav"))
        self.assertIsNone(hb.TOKEN.match("Filenames:"))


if __name__ == "__main__":
    unittest.main()
