"""Archive checks, selection manifests and reference readers of pitch_corpora.py."""
import io
import json
import re
from pathlib import Path
from types import SimpleNamespace
import tempfile
import unittest
from unittest import mock
import zipfile
import zlib

import numpy as np

import pitch_corpora as pc

HERE = Path(__file__).resolve().parent


def remote(data):
    """A stand-in for egg_corpora.get serving byte ranges of data."""
    def get(url, a=None, b=None, tries=12):
        if a is None:
            return data, {}
        return data[a:b + 1], {"Content-Range": f"bytes {a}-{b}/{len(data)}"}
    return get


def make_zip(members):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
        for name, content in members.items():
            z.writestr(name, content)
    return buf.getvalue()


class ArchiveTests(unittest.TestCase):
    def test_index_keeps_names_sizes_and_crc(self):
        members = {"a/x.wav": b"\x01\x02" * 500, "a/y.f0": b"100 1 0 0\n" * 20, "overview.csv": b"id\n1\n"}
        stub = SimpleNamespace(get=remote(make_zip(members)))
        with mock.patch.object(pc, "_eco", return_value=stub):
            idx = pc.zip_index("u")
        self.assertEqual({e[0]: (e[2], e[5]) for e in idx},
                         {n: (len(c), zlib.crc32(c)) for n, c in members.items()})

    def test_listing_digest_ignores_order_and_sees_crc(self):
        idx = [("b", 1, 2, 0, 8, 7), ("a", 1, 2, 9, 8, 5)]
        self.assertEqual(pc.listing_digest(idx), pc.listing_digest(idx[::-1]))
        self.assertNotEqual(pc.listing_digest(idx), pc.listing_digest([idx[0], ("a", 1, 2, 9, 8, 6)]))

    def test_checked_index_rejects_a_changed_listing(self):
        idx = [("a", 1, 2, 0, 8, 5)]
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "index.json"
            p.write_text(json.dumps(idx))
            self.assertEqual(pc.checked_index(p, "u", pc.listing_digest(idx)), idx)
            with self.assertRaises(ValueError):
                pc.checked_index(p, "u", "0" * 64)

    def test_members_are_checked_and_refetched(self):
        good, other = b"laryngograph" * 10, b"something else"
        entry = ("d/x.wav", len(good), len(good), 0, 0, zlib.crc32(good))
        calls = []

        def fetch_entries(url, entries, dst_of, gap, block):
            calls.append([e[0] for e in entries])
            for e in entries:
                dst_of(e[0]).write_bytes(good)

        stub = SimpleNamespace(get=remote(b""), fetch_entries=fetch_entries)
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(pc, "_eco", return_value=stub):
            dst = lambda n: Path(tmp) / Path(n).name  # noqa: E731
            self.assertEqual(pc.fetch_members("u", [entry], dst), 1)
            self.assertEqual(pc.fetch_members("u", [entry], dst), 0)
            dst("x.wav").write_bytes(other)
            self.assertEqual(pc.fetch_members("u", [entry], dst), 1)
            self.assertEqual(dst("x.wav").read_bytes(), good)
            self.assertEqual(len(calls), 2)

            def corrupt(url, entries, dst_of, gap, block):
                for e in entries:
                    dst_of(e[0]).write_bytes(other)

            stub.fetch_entries = corrupt
            dst("x.wav").unlink()
            with self.assertRaises(ValueError):
                pc.fetch_members("u", [entry], dst)

    def test_pins_cover_every_archive(self):
        self.assertEqual(len(pc.PINS), 11)
        self.assertTrue(all(re.fullmatch(r"[0-9a-f]{64}", v) for v in pc.PINS.values()))
        self.assertIn(pc.nfc("svd/Reinke_Ödem"), pc.PINS)


class PtdbTests(unittest.TestCase):
    def index(self):
        idx = []
        for spk in ("F01", "M01"):
            for k in range(35):
                for kind, ext in (("MIC", "wav"), ("LAR", "wav"), ("REF", "f0")):
                    if spk == "M01" and kind == "MIC" and k == 3:
                        continue
                    sex = "FEMALE" if spk[0] == "F" else "MALE"
                    idx.append((f"SPEECH DATA/{sex}/{kind}/{spk}/{kind.lower()}_{spk}_si{k:03d}.{ext}", 1, 1, 0, 8, 0))
        return idx

    def test_first30_follows_egg_corpora(self):
        ids = pc.ptdb_first30(self.index())
        self.assertEqual(sum(i.startswith("F01_") for i in ids), 30)
        # M01 has no microphone file for si003: 30 microphone files run to
        # si030, and laryngograph si003 has no pair.
        self.assertEqual(sum(i.startswith("M01_") for i in ids), 29)
        self.assertNotIn("M01_si003", ids)
        self.assertNotIn("F01_si030", ids)

    def test_entries_by_utterance(self):
        sel = pc.ptdb_entries(self.index(), ("MIC", "REF"), {"F01_si001"})
        self.assertEqual(list(sel), ["F01_si001"])
        self.assertEqual(sorted(sel["F01_si001"]), ["MIC", "REF"])

    def test_reference_frame_times_and_voicing(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "ref.f0"
            p.write_text("0 0 10 0.1\n120.5 1 300 0.9\n0 0 5 0.1\n")
            t, f, code = pc.ptdb_reference(p)
            np.testing.assert_allclose(t, [0.016, 0.026, 0.036])
            np.testing.assert_array_equal(f, [0, 120.5, 0])
            self.assertEqual(list(code), ["U", "V", "U"])
            p.write_text("120 0 10 0.1\n")
            with self.assertRaises(ValueError):
                pc.ptdb_reference(p)


class KeeleTests(unittest.TestCase):
    def test_reference_codes_and_uncertain_kinds(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "pitch.npy"
            a = np.zeros(5, dtype=[("pitch", "<f8")])
            a["pitch"] = [0, 120, -20000, -35, 130]
            np.save(p, a)
            t, f, code = pc.keele_reference(p)
            np.testing.assert_allclose(t, 0.005 + 0.01 * np.arange(5))
            self.assertEqual(list(code), ["U", "V", "X", "X", "V"])
            np.testing.assert_array_equal(f, [0, 120, 0, 0, 130])
            self.assertEqual(pc.keele_uncertain_kinds(p), (1, 1))

    def test_sentences_of_at_least_the_minimum(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "_metadata.json"
            p.write_text(json.dumps({"transcription": [{"begin": 0, "end": 19999}, {"begin": 20000, "end": 45000}]}))
            self.assertEqual(pc.keele_sentences(p, 20000), [(1, 20000, 45000)])


class FdaTests(unittest.TestCase):
    def test_contour_sections_and_grid(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "x.fx"
            p.write_bytes(b"XMG header\nlines\x0c\n100 200\n110 220\n=\n300 150\n=\n500 100\n520 120\n")
            s = pc.fda_sections(p)
            self.assertEqual([len(x) for x in s], [2, 1, 2])
            grid = np.array([0.09, 0.105, 0.2, 0.3, 0.51])
            f, code = pc.fda_on_grid(s, grid)
            self.assertEqual(list(code), ["U", "V", "U", "V", "V"])
            np.testing.assert_allclose(f, [0, 210, 0, 150, 110])


class TrackAtTests(unittest.TestCase):
    """A tracker with frames every 10 ms from an instant of its own, whose F0
    is 100 Hz plus the time in ms, read from a ramp in the recording."""

    def tracker(self, first):
        def track(wav):
            x, sr = pc.read_wav(wav)
            t = first + 0.01 * np.arange(int((len(x) / sr - first) / 0.01))
            return t, 100 + 32768 * x[np.round(t * sr).astype(int)] / 20
        return track

    def read(self, first, times):
        with tempfile.TemporaryDirectory() as tmp:
            return pc.track_at(self.tracker(first), np.arange(20000).astype("<i2"), 20000, times, Path(tmp) / "a.wav")

    def test_a_frame_falls_on_every_requested_time(self):
        times = 0.0317 + 0.01 * np.arange(90)
        for first in (0.0133, 0.0219, 0.0317):
            np.testing.assert_allclose(self.read(first, times), 100 + 1000 * times, atol=0.06)

    def test_times_without_a_frame_are_nan(self):
        f = self.read(0.0133, -0.0183 + 0.01 * np.arange(120))
        self.assertTrue(np.isnan(f[:4]).all() and np.isnan(f[-15:]).all())
        self.assertTrue(np.isfinite(f[5:95]).all())


class ManifestTests(unittest.TestCase):
    def test_heldout_selection(self):
        d = pc.heldout_selection()
        pairs = d["pairs"]
        self.assertEqual(len(pairs), 785)
        self.assertEqual(sum(p["kind"] == "vowel" for p in pairs), 392)
        self.assertEqual(len({p["session"] for p in pairs}), 393)
        self.assertEqual(d["counts"]["pairs"], len(pairs))
        self.assertEqual(set(d["zip_md5"]), {p["zip_file"] for p in pairs})
        self.assertEqual(len({(p["session"], p["kind"]) for p in pairs}), 785)
        zips = {}
        for p in pairs:
            zips.setdefault(p["session"], set()).add(p["zip"])
        self.assertTrue(all(len(v) == 1 for v in zips.values()))
        for p in pairs:
            pre = "a_n" if p["kind"] == "vowel" else "phrase"
            self.assertTrue(p["speech"]["member"].endswith(f"/{p['session']}-{pre}.nsp"))
            self.assertEqual(p["egg"]["member"], p["speech"]["member"][:-4] + "-egg.egg")
            self.assertEqual(pc.svd_tag(p["zip_file"]), p["zip"])
            for part in ("speech", "egg"):
                self.assertRegex(p[part]["sha256"], r"^[0-9a-f]{64}$")
        by_speaker = {}
        for p in pairs:
            by_speaker.setdefault(p["speaker"], set()).add(p["sex"])
        self.assertTrue(all(len(v) == 1 for v in by_speaker.values()))

    def test_ptdb_selection(self):
        d = json.loads((HERE / "egg_octave_ptdb.json").read_text())
        ids = d["ids"]
        self.assertEqual(len(ids), 4718)
        self.assertEqual(len(set(ids)), 4718)
        self.assertEqual(ids, sorted(ids))
        self.assertTrue(all(re.fullmatch(r"[FM]\d\d_s[aix]\d+", i) for i in ids))
        self.assertEqual(len(d["speakers"]), 20)
        self.assertEqual(sum(d["speakers"].values()), 4718)


if __name__ == "__main__":
    unittest.main()
