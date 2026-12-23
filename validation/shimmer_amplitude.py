"""Praat's shimmer rules, worked out from its output; no source code was read.

1. Which pulses have an amplitude: Praat's amplitudes by period (To
   AmplitudeTier (period)) against conditions on the two periods of a pulse.
2. The maximum amplitude factor: Get shimmer (local) recomputed from those
   amplitudes with and without a limit on their ratio.
3. The amplitude window: Gaussian and Hann windows of several widths on every
   sixth public recording, the best one checked on another sixth.

Usage: shimmer_amplitude.py
"""
import statistics as st
from pathlib import Path

import numpy as np
import parselmouth
from parselmouth.praat import call

HERE = Path(__file__).parent
FILES = sorted((HERE / "wavs" / "public").glob("*.wav"))
LO, HI, PF, AF = 1e-4, 0.02, 1.3, 1.6


def praat_pulses(snd):
    pp = call([snd, snd.to_pitch_cc(pitch_floor=75, pitch_ceiling=600)], "To PointProcess (cc)")
    t = np.array([call(pp, "Get time from index", i) for i in range(1, call(pp, "Get number of points") + 1)])
    return pp, t


def measured(t):
    """Pulses whose two periods lie within the floor, the ceiling and the
    period factor."""
    m = np.zeros(len(t), bool)
    for i in range(1, len(t) - 1):
        a, b = t[i] - t[i - 1], t[i + 1] - t[i]
        m[i] = LO <= a <= HI and LO <= b <= HI and max(a / b, b / a) <= PF
    return m


def shimmer(amps, m, factor=True):
    """Shimmer over pairs of consecutive measured pulses, within the amplitude
    factor when `factor`; the mean is over all measured amplitudes."""
    num = cnt = 0
    for i in range(1, len(m)):
        if m[i] and m[i - 1]:
            a, b = amps[i - 1], amps[i]
            if factor and max(a / b, b / a) > AF:
                continue
            num += abs(b - a); cnt += 1
    return (num / cnt) / np.mean(amps[m]) if cnt else np.nan


def window_amplitude(x, sr, ti, T, kind, width):
    if kind == "gauss":
        s = T / width
        lo, hi = int(np.ceil((ti - 3 * s) * sr)), int(np.floor((ti + 3 * s) * sr)) + 1
        w = np.exp(-0.5 * ((np.arange(lo, hi) / sr - ti) / s) ** 2)
    else:
        h = width * T
        lo, hi = int(np.ceil((ti - h) * sr)), int(np.floor((ti + h) * sr)) + 1
        w = 0.5 + 0.5 * np.cos(np.pi * (np.arange(lo, hi) / sr - ti) / h)
    return np.sqrt(np.sum(w * x[lo:hi] ** 2) / np.sum(w))


def main():
    # 1 and 2: Praat's own amplitudes.
    agree = total = 0
    with_factor, without_factor = [], []
    for f in FILES[::12]:
        snd = parselmouth.Sound(str(f))
        pp, t = praat_pulses(snd)
        at = call([snd, pp], "To AmplitudeTier (period)", 0, 0, LO, HI, PF)
        n = call(at, "Get number of points")
        tt = np.array([call(at, "Get time from index", i) for i in range(1, n + 1)])
        tv = np.array([call(at, "Get value at index", i) for i in range(1, n + 1)])
        m = measured(t)
        # Tier points lie at pulse times; match each pulse to the nearest.
        j = np.clip(np.searchsorted(tt, t), 1, max(1, n - 1))
        near = np.where(np.abs(tt[j] - t) < np.abs(tt[j - 1] - t), j, j - 1)
        has = np.abs(tt[near] - t) < 1e-6
        agree += int(np.sum(has == m)); total += len(t)
        amps = np.where(has, tv[near], np.nan)
        ref = call([snd, pp], "Get shimmer (local)", 0, 0, LO, HI, PF, AF)
        ref_off = call([snd, pp], "Get shimmer (local)", 0, 0, LO, HI, PF, 1e9)
        with_factor.append(abs(shimmer(amps, m) - ref) / ref)
        without_factor.append(abs(shimmer(amps, m, factor=False) - ref_off) / ref_off)
    print(f"1. The rule predicts which of {total} Praat pulses carry an amplitude for {agree} ({agree / total:.3%}).")
    print(f"2. Shimmer from Praat's own amplitudes against Get shimmer (local), {len(with_factor)} recordings:")
    print(f"   factor 1.6 as a ratio limit: median |difference| {st.median(with_factor):.2%}, largest {max(with_factor):.2%}")
    print(f"   factor off in both:          median |difference| {st.median(without_factor):.2%}, largest {max(without_factor):.2%}")

    # 3: the window, chosen on one set and checked on another.
    cands = [("gauss", d) for d in (8, 10, 12, 14, 16, 18)] + [("hann", w) for w in (0.12, 0.15, 0.18, 0.2, 0.25)]
    sets = {"choice": FILES[::6], "check": FILES[3::6]}
    errs = {s: {c: [] for c in cands} for s in sets}
    for s, files in sets.items():
        for f in files:
            snd = parselmouth.Sound(str(f))
            x, sr = snd.values[0], snd.sampling_frequency
            pp, t = praat_pulses(snd)
            m = measured(t)
            ref = call([snd, pp], "Get shimmer (local)", 0, 0, LO, HI, PF, AF)
            for c in cands:
                amps = np.full(len(t), np.nan)
                for i in np.flatnonzero(m):
                    amps[i] = window_amplitude(x, sr, t[i], (t[i + 1] - t[i - 1]) / 2, *c)
                errs[s][c].append((shimmer(amps, m) - ref) / ref)
    print("3. Windows against Praat's shimmer, with the rule of step 1:")
    for c in sorted(cands, key=lambda c: st.median(abs(v) for v in errs["choice"][c])):
        line = "   " + f"{c[0]} {c[1]}".ljust(12)
        for s in sets:
            e = errs[s][c]
            line += f"  {s}: median {st.median(e):+.2%}, median |.| {st.median(abs(v) for v in e):.2%}, largest {max(abs(v) for v in e):.2%}"
        print(line)


if __name__ == "__main__":
    main()
