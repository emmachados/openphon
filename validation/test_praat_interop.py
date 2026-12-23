"""Files written by Praat read correctly in openphon, and the reverse.

Praat 6.1.38 (embedded in parselmouth) writes the TextGrids and WAVs; the
openphon CLI reads them, and Praat reads the TextGrids openphon writes.
"""

import csv
import io
import subprocess
import tempfile
import unittest
from pathlib import Path

import numpy as np
import parselmouth
from parselmouth.praat import call

CLI = Path(__file__).parent.parent / "cli"
LABELS = ('he said "hola"', "ʃaˈla ñ é", "", "a\nb", "x, y")


def build_cli():
    subprocess.run(["cargo", "build", "--locked", "--manifest-path", str(CLI / "Cargo.toml")],
                   check=True, capture_output=True)
    return CLI / "target" / "debug" / "openphon"


def praat_textgrid(end=1.2345678901234):
    tg = call("Create TextGrid", 0.0, end, "words phones bursts", "bursts")
    call(tg, "Insert boundary", 1, end / 3.7)
    call(tg, "Insert boundary", 1, end / 1.7)
    call(tg, "Insert boundary", 1, end / 1.2)
    for i, label in enumerate(LABELS[:4], 1):
        call(tg, "Set interval text", 1, i, label)
    call(tg, "Insert boundary", 2, end / 2)
    call(tg, "Set interval text", 2, 2, LABELS[4])
    call(tg, "Insert point", 3, end / 9.1, "rel")
    call(tg, "Insert point", 3, end / 1.1, "")
    return tg


def contents(tg):
    """Every time and label of a TextGrid, as Praat reports them."""
    out = [call(tg, "Get start time"), call(tg, "Get end time")]
    for t in range(1, call(tg, "Get number of tiers") + 1):
        name = call(tg, "Get tier name", t)
        if call(tg, "Is interval tier", t):
            items = [(call(tg, "Get start time of interval", t, i),
                      call(tg, "Get end time of interval", t, i),
                      call(tg, "Get label of interval", t, i))
                     for i in range(1, call(tg, "Get number of intervals", t) + 1)]
        else:
            items = [(call(tg, "Get time of point", t, i), call(tg, "Get label of point", t, i))
                     for i in range(1, call(tg, "Get number of points", t) + 1)]
        out.append((name, items))
    return out


class PraatInteropTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.exe = build_cli()

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def openphon(self, *args):
        p = subprocess.run([str(self.exe), *map(str, args)], capture_output=True, text=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        return p.stdout

    def test_textgrid_round_trip_through_openphon_is_exact(self):
        tg = praat_textgrid()
        expected = contents(tg)
        for command in ("Save as text file", "Save as short text file"):
            with self.subTest(command=command):
                src = self.dir / "praat.TextGrid"
                out = self.dir / "openphon.TextGrid"
                call(tg, command, str(src))
                # Non-ASCII labels make Praat write UTF-16.
                self.assertIn(src.read_bytes()[:2], (b"\xfe\xff", b"\xff\xfe"))
                summary = self.openphon("textgrid", src)
                self.assertIn('interval tier "words": 4 intervals (3 labelled)', summary)
                self.assertIn('point tier "bursts": 2 points', summary)
                self.openphon("textgrid", src, "--write", out)
                self.assertEqual(contents(parselmouth.read(str(out))), expected)

    def test_ascii_textgrid_written_by_praat_as_plain_text(self):
        tg = call("Create TextGrid", 0.0, 2.0, "a", "")
        call(tg, "Insert boundary", 1, 0.25)
        call(tg, "Set interval text", 1, 1, "plain")
        src, out = self.dir / "ascii.TextGrid", self.dir / "back.TextGrid"
        call(tg, "Save as text file", str(src))
        self.assertTrue(src.read_bytes().startswith(b'File type = "ooTextFile"'))
        self.openphon("textgrid", src, "--write", out)
        self.assertEqual(contents(parselmouth.read(str(out))), contents(tg))

    def test_wav_formats_praat_writes(self):
        snd = call("Create Sound from formula", "s", 2, 0, 0.5, 22050,
                   "0.4*sin(2*pi*150*x) + (row-1)*0.1*sin(2*pi*300*x)")
        peak = float(np.max(np.abs(snd.values.mean(axis=0))))
        tracks = {}
        for command, name in (("Save as WAV file", "p16"), ("Save as 24-bit WAV file", "p24"),
                              ("Save as 32-bit WAV file", "p32")):
            with self.subTest(format=name):
                path = self.dir / f"{name}.wav"
                call(snd, command, str(path))
                info = self.openphon("info", path).splitlines()
                self.assertIn("22050 Hz, 2 ch, 11025 samples, 0.500 s", info[0])
                self.assertIn(f"peak |sample| = {peak:.4f}", info[1])
                rows = list(csv.reader(io.StringIO(self.openphon("intensity", path))))[1:]
                tracks[name] = np.array([[float(x) for x in r] for r in rows])
        # 16-bit quantisation at this level moves intensity by far less than 0.01 dB.
        for name in ("p16", "p24"):
            np.testing.assert_array_equal(tracks[name][:, 0], tracks["p32"][:, 0])
            np.testing.assert_allclose(tracks[name][:, 1], tracks["p32"][:, 1], atol=0.01)

    def test_measure_reads_praat_annotation_times_and_labels(self):
        end = 0.6
        snd = call("Create Sound from formula", "s", 1, 0, end, 16000, "0.3*sin(2*pi*140*x)")
        wav = self.dir / "s.wav"
        call(snd, "Save as WAV file", str(wav))
        tg = praat_textgrid(end)
        call(tg, "Save as text file", str(self.dir / "s.TextGrid"))
        rows = list(csv.DictReader(io.StringIO(self.openphon("measure", wav, "--all"))))
        intervals = contents(tg)[2][1]
        self.assertEqual([r["label"] for r in rows], [label for _, _, label in intervals])
        for r, (t0, t1, _) in zip(rows, intervals):
            self.assertAlmostEqual(float(r["tmin_s"]), t0, delta=5e-7)
            self.assertAlmostEqual(float(r["tmax_s"]), t1, delta=5e-7)
            self.assertAlmostEqual(float(r["duration_s"]), t1 - t0, delta=1e-6)
        points = list(csv.DictReader(io.StringIO(
            self.openphon("measure", wav, "--tier", "bursts", "--rel-tier", "words"))))
        self.assertEqual([p["label"] for p in points], ["rel"])
        t = end / 9.1
        word = next(i for i in intervals if i[0] <= t < i[1])
        self.assertEqual(points[0]["rel_label"], word[2])
        self.assertAlmostEqual(float(points[0]["to_start_s"]), t - word[0], delta=1e-6)
        self.assertAlmostEqual(float(points[0]["to_end_s"]), word[1] - t, delta=1e-6)


if __name__ == "__main__":
    unittest.main()
