"""Rules of reference_position.py on known closures, and the kept positions."""
import importlib.util
import json
import unittest

import numpy as np

import pitch_corpora as pc
import reference_position as rp

HAVE_SCIPY = importlib.util.find_spec("scipy") is not None
SR = 20000


def f0_at(t):
    return 150 + 40 * np.sin(2 * np.pi * 1.5 * t)


def closure_times(seconds=4.0):
    """Closures to the given time; the signals go on for a second without."""
    times, t = [], 0.02
    while t < seconds:
        times.append(t)
        t += 1 / f0_at(t + 0.5 / f0_at(t))
    return np.array(times)


def pulses(times, seconds, decay):
    """Steps at the given times that decay, like the contact after a closure."""
    x = np.zeros(int(seconds * SR))
    for t0 in times:
        i = int(np.ceil(t0 * SR))
        n = np.arange(i, min(len(x), i + int(8 * decay * SR)))
        x[n] += np.exp(-(n / SR - t0) / decay)
    return x


class ClosureTests(unittest.TestCase):
    def test_f0_between_period_midpoints_and_none_outside(self):
        run = np.array([0.100, 0.110, 0.118])
        f = rp.period_f0([run], np.array([0.09, 0.105, 0.1095, 0.114, 0.12]))
        np.testing.assert_allclose(f, [0, 100, 112.5, 125, 0])

    @unittest.skipUnless(HAVE_SCIPY, "needs SciPy")
    def test_closures_are_found_at_either_polarity_and_not_in_noise(self):
        truth = closure_times()
        x = pulses(truth, 5.0, 0.002)
        for sign in (1, -1):
            found = np.concatenate(rp.closure_runs(sign * x, SR))
            self.assertGreater(len(found), 0.97 * len(truth))
            nearest = np.abs(found[:, None] - truth[None]).min(1)
            self.assertLess(np.median(nearest), 2e-4)
        noise = np.random.default_rng(3).normal(size=2 * SR)
        self.assertLess(sum(r[-1] - r[0] for r in rp.closure_runs(noise, SR)), 0.2)


@unittest.skipUnless(HAVE_SCIPY, "needs SciPy")
class MeasureTests(unittest.TestCase):
    def test_a_known_lag_is_recovered(self):
        runs = rp.closure_runs(pulses(closure_times(), 5.0, 0.002), SR)
        t = 0.005 + 0.01 * np.arange(395)
        for lag in (-0.0047, 0.0, 0.0032):
            dev, speed, _ = rp.lag_evidence(runs, t, f0_at(t + lag), np.ones(len(t), bool))
            self.assertAlmostEqual(rp.best_lag([(dev, speed)]), 1000 * lag, delta=0.25)

    def test_unvoiced_frames_and_other_octaves_are_not_used(self):
        runs = rp.closure_runs(pulses(closure_times(), 5.0, 0.002), SR)
        t = 0.105 + 0.01 * np.arange(300)
        f, voiced = f0_at(t), np.ones(len(t), bool)
        f[:50] /= 2
        voiced[50:100] = False
        _, _, use = rp.lag_evidence(runs, t, f, voiced)
        self.assertFalse(use[:100].any())
        self.assertGreater(use[100:].sum(), 150)

    def test_the_delay_of_the_sound_is_recovered(self):
        truth = closure_times()
        for late in (0.0005, 0.0015):
            z, periods = rp.energy_phases([truth], pulses(truth + late, 5.0, 0.0002), SR)
            self.assertAlmostEqual(rp.delay(z, periods), 1000 * late, delta=0.25)


class PositionTests(unittest.TestCase):
    def test_keele_shares_the_lag_by_sex_except_a_short_reference(self):
        lag = {"m1": 2.0, "m2": -6.0, "m3": -7.0, "f1": -5.0}
        speakers = {s: {"sex": s[0], "lag_ms": v, "lag_error_ms": 0.5 if s == "m2" else 1.0,
                        "reference_frames_short": int(s == "m1")} for s, v in lag.items()}
        used = {s: rp.shared_lag(d, speakers) for s, d in speakers.items()}
        self.assertEqual(used["m1"], 2.0)
        self.assertEqual(used["f1"], -5.0)
        self.assertAlmostEqual(used["m2"], (4 * -6.0 + -7.0) / 5)
        self.assertEqual(used["m2"], used["m3"])

    def test_kept_positions_cover_every_speaker_and_add_up(self):
        kept = json.loads(pc.POSITIONS.read_text())["corpora"]
        self.assertEqual(set(kept["keele"]), {f"{s}{k}" for s in "fm" for k in range(1, 6)})
        self.assertEqual(set(kept["fda"]), {"rl", "sb"})
        self.assertEqual(set(kept["ptdb"]), {f"{s}{k:02d}" for s in "FM" for k in range(1, 11)})
        self.assertEqual([s for s, d in kept["keele"].items() if d["reference_frames_short"]], ["m1"])
        for corpus, speakers in kept.items():
            read = pc.reference_positions(corpus)
            for s, d in speakers.items():
                self.assertAlmostEqual(d["position_ms"], d["lag_used_ms"] + d["delay_ms"])
                self.assertAlmostEqual(read[s][1], d["position_ms"] / 1000)
                self.assertLess(abs(d["position_ms"]), 10)


if __name__ == "__main__":
    unittest.main()
