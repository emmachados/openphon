"""The synthetic tier's ground truth must be what the generators produce."""

import hashlib
import json
import math
import tempfile
import unittest
import wave
from pathlib import Path
from unittest.mock import patch

import numpy as np

import synthesize
from synthesize import (GRID_BW, GRID_F0, GRID_MIN_SPACING, SR, amplitude_contour,
                        grid_cells, grid_vowel, impulse_train, resonator,
                        resonator_glide, rosenberg_train, vowel)

HERE = Path(__file__).parent


def impulse(n):
    x = np.zeros(n)
    x[0] = 1.0
    return x


class ResonatorTests(unittest.TestCase):
    def test_impulse_response_has_the_stated_pole(self):
        # A two-pole resonator with poles r*exp(+-i*theta) has impulse response
        # r^n sin((n+1) theta) / sin(theta).
        for freq, bw, sr in ((700, 80, SR), (2600, 120, SR), (300, 60, 16000)):
            r = math.exp(-math.pi * bw / sr)
            theta = 2 * math.pi * freq / sr
            n = np.arange(2000)
            expected = r ** n * np.sin((n + 1) * theta) / math.sin(theta)
            np.testing.assert_allclose(resonator(impulse(2000), freq, bw, sr=sr),
                                       expected, atol=1e-9)

    def test_spectral_peak_lies_below_the_pole(self):
        # compare.py scores against the pole, which lies above the peak.
        freq, bw = 700.0, 80.0
        h = resonator(impulse(8192), freq, bw)
        n_fft = 1 << 20
        spectrum = np.abs(np.fft.rfft(h, n_fft))
        peak_hz = np.argmax(spectrum) * SR / n_fft
        r = math.exp(-math.pi * bw / SR)
        theta = 2 * math.pi * freq / SR
        analytic = math.acos((1 + r * r) / (2 * r) * math.cos(theta)) * SR / (2 * math.pi)
        self.assertLess(peak_hz, freq)
        self.assertAlmostEqual(peak_hz, analytic, delta=SR / n_fft)

    def test_glide_with_constant_frequency_is_the_fixed_resonator(self):
        x = np.random.default_rng(3).standard_normal(3000)
        np.testing.assert_allclose(resonator_glide(x, lambda t: 1220.0, 90),
                                   resonator(x, 1220.0, 90), atol=1e-9)


class SourceTests(unittest.TestCase):
    def test_impulse_train_period_is_sr_over_f0(self):
        x = impulse_train(100.0, 1.0)
        pos = np.flatnonzero(x)
        self.assertTrue(set(np.diff(pos)) <= {440, 441, 442})
        self.assertAlmostEqual(float(np.mean(np.diff(pos))), SR / 100.0, delta=0.05)
        self.assertIn(len(pos), (99, 100))
        self.assertTrue(np.all(x[x != 0] == 1.0))

    def test_impulse_train_follows_a_glide(self):
        f0 = lambda t: 100.0 + 100.0 * t / 1.5
        pos = np.flatnonzero(impulse_train(f0, 1.5))
        periods = np.diff(pos)
        mids = (pos[1:] + pos[:-1]) / 2 / SR
        np.testing.assert_allclose(SR / periods, f0(mids), rtol=0.01)

    def test_jitter_is_seeded_and_has_the_requested_spread(self):
        a = impulse_train(110.0, 2.0, jitter=0.02)
        np.testing.assert_array_equal(a, impulse_train(110.0, 2.0, jitter=0.02))
        self.assertFalse(np.array_equal(a, impulse_train(110.0, 2.0, jitter=0.02, seed=1)))
        ratios = np.diff(np.flatnonzero(a)) / (SR / 110.0)
        self.assertAlmostEqual(float(np.mean(ratios)), 1.0, delta=0.01)
        self.assertAlmostEqual(float(np.std(ratios)), 0.02, delta=0.006)

    def test_rosenberg_pulses_integrate_to_unit_flow_and_close(self):
        f0, dur = 125.0, 0.4
        x = rosenberg_train(f0, dur)
        flow = np.cumsum(x)
        period = SR / f0
        n_cycles = int(dur * f0)
        for c in range(n_cycles - 1):
            start = int(round(c * period))
            cycle = flow[start:int(round((c + 1) * period))]
            self.assertAlmostEqual(float(cycle.max()), 1.0, delta=0.002)
            # Closed phase: the flow is zero after open_q + close_q = 0.9
            # period.
            self.assertAlmostEqual(float(cycle[int(0.95 * period)]), 0.0, delta=1e-9)
        self.assertEqual(len(x), int(SR * dur))

    def test_shimmer_scales_cycle_amplitudes(self):
        x = rosenberg_train(125.0, 1.0, shimmer=0.1)
        flow = np.cumsum(x)
        period = SR / 125.0
        peaks = [flow[int(round(c * period)):int(round((c + 1) * period))].max()
                 for c in range(120)]
        self.assertGreater(float(np.std(peaks)), 0.05)
        self.assertLess(float(np.std(peaks)), 0.15)


class EnvelopeTests(unittest.TestCase):
    def test_contour_fades_to_zero_and_peaks_mid_utterance(self):
        env = amplitude_contour(np.ones(SR))
        self.assertEqual(env[0], 0.0)
        self.assertEqual(env[-1], 0.0)
        self.assertAlmostEqual(float(env[SR // 2]), 1.0, places=4)
        self.assertAlmostEqual(float(env[int(0.2 * SR)]), 1 - 0.25 * 0.6 ** 2, places=4)

    def test_contour_on_a_signal_shorter_than_its_fades(self):
        self.assertEqual(len(amplitude_contour(np.ones(100))), 100)


class VowelTests(unittest.TestCase):
    FORMANTS = [(700, 80), (1220, 90), (2600, 120), (3500, 160)]

    def test_peak_is_normalised(self):
        x = vowel(110, self.FORMANTS, dur_s=0.3)
        self.assertAlmostEqual(float(np.max(np.abs(x))), 0.3)

    def test_noise_is_added_at_the_requested_snr(self):
        clean = vowel(110, self.FORMANTS, dur_s=0.3)
        for snr in (10, 20):
            noisy = vowel(110, self.FORMANTS, dur_s=0.3, snr_db=snr)
            scale = float(np.dot(noisy, clean) / np.dot(clean, clean))
            residual = noisy / scale - clean
            got = 20 * math.log10(np.sqrt(np.mean(clean ** 2)) /
                                  np.sqrt(np.mean(residual ** 2)))
            self.assertAlmostEqual(got, snr, delta=0.3)

    def test_other_sample_rates_keep_the_duration(self):
        self.assertEqual(len(vowel(110, self.FORMANTS, dur_s=0.2, sr=16000)), 3200)


class GridTests(unittest.TestCase):
    def test_grid_design(self):
        cells = grid_cells()
        # F1 x F2 pairs at least 400 Hz apart: 5 + 5 + 4 + 4 = 18, x 7 F0 x 2 pole counts.
        self.assertEqual(len(cells), 252)
        self.assertEqual(len({stem for stem, _, _ in cells}), 252)
        for stem, f0, poles in cells:
            self.assertIn(f0, GRID_F0)
            self.assertIn(len(poles), (4, 5))
            self.assertGreaterEqual(poles[1][0] - poles[0][0], GRID_MIN_SPACING)
            self.assertEqual([bw for _, bw in poles], list(GRID_BW[:len(poles)]))
            self.assertTrue(stem.endswith(f"_p{len(poles)}"))
            self.assertEqual([f for f, _ in poles], sorted(f for f, _ in poles))

    def test_truth_table_is_the_one_the_published_report_scored(self):
        report = json.loads((HERE / "release_formant_grid.json").read_text())
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(synthesize, "OUT", Path(tmp)), \
                patch.object(synthesize, "grid_vowel", lambda f0, poles: np.zeros(8)), \
                patch("builtins.print"):
            synthesize.write_grid()
            truth = (Path(tmp) / "formantgrid" / "truth.json").read_bytes()
        self.assertEqual(hashlib.sha256(truth).hexdigest(), report["truth_sha256"])
        self.assertEqual(len(json.loads(truth)["cells"]), report["n_cells"])

    def test_grid_vowel_fades_and_normalises(self):
        x = grid_vowel(200.0, [(600, 60), (1700, 90)])
        self.assertEqual(len(x), int(0.5 * SR))
        self.assertEqual(x[0], 0.0)
        self.assertEqual(x[-1], 0.0)
        self.assertAlmostEqual(float(np.max(np.abs(x))), 0.3)


class WriteWavTests(unittest.TestCase):
    def test_writes_clipped_16_bit_mono(self):
        samples = np.array([0.0, 0.5, -0.5, 1.5, -1.5])
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(synthesize, "OUT", Path(tmp)), patch("builtins.print"):
            synthesize.write_wav("t.wav", samples, sr=16000)
            synthesize.write_wav("s.wav", samples, stress=True)
            with wave.open(str(Path(tmp) / "t.wav")) as w:
                self.assertEqual((w.getnchannels(), w.getsampwidth(), w.getframerate()),
                                 (1, 2, 16000))
                pcm = np.frombuffer(w.readframes(5), dtype="<i2")
            self.assertTrue((Path(tmp) / "stress" / "s.wav").exists())
        np.testing.assert_array_equal(pcm, [0, 16383, -16383, 32767, -32767])


if __name__ == "__main__":
    unittest.main()
