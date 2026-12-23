"""Where the published F0 references of KEELE, FDA and PTDB-TUG lie in time,
measured from the laryngograph without any pitch tracker.

The position of a speaker's reference frames, relative to the documented
times, is the sum of two parts:

lag    to the time on the laryngograph whose F0, from single closure periods,
       fits the published F0 best
delay  of the sound behind the closure that produces it

laryngograph_pitch.py and egg_voicing.py read the trackers there. Needs SciPy.

Usage: reference_position.py CORPUS [CORPUS ...] CACHE [--out FILE] [--jobs N]
"""
import argparse
import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import pitch_corpora as pc  # noqa: E402

CORPORA = ("keele", "fda", "ptdb")
LAGS = np.arange(-12, 13, 0.5) / 1000
PTDB_PER_SPEAKER = 40
SHORTEST, LONGEST, RATIO, MIN_PEAKS = 0.002, 1 / 60, 1.6, 4


# Closures

def derivative(x, sr):
    from scipy.signal import butter, sosfiltfilt
    from scipy.stats import skew
    y = sosfiltfilt(butter(2, 40, "high", fs=sr, output="sos"), x - x.mean())
    y = sosfiltfilt(butter(4, min(2000, 0.45 * sr), "low", fs=sr, output="sos"), y)
    d = np.gradient(y)
    return d if skew(d) >= 0 else -d


def levels(d, sr):
    """P and N of a derivative: the usual height of a closure, and the noise,
    from the quietest tenth of 10 ms blocks."""
    from scipy.signal import find_peaks
    peaks, found = find_peaks(d, height=0.25 * np.percentile(d, 99.5), distance=max(1, int(SHORTEST * sr)))
    n = max(1, int(0.01 * sr))
    noise = np.percentile(d[:len(d) // n * n].reshape(-1, n).max(1), 10)
    return (np.percentile(found["peak_heights"], 90) if len(peaks) else np.inf), noise


def closure_runs(x, sr):
    """[closure times in s] of every run of regular closures in a laryngograph
    signal."""
    d = derivative(x, sr)
    height, noise = levels(d, sr)
    return runs_above(d, sr, max(0.2 * height, 1.5 * noise))


def runs_above(d, sr, threshold):
    from scipy.signal import find_peaks
    p, _ = find_peaks(d[:-1], height=threshold, distance=max(1, int(SHORTEST * sr)))
    p = p[p > 0]
    if len(p) < MIN_PEAKS:
        return []
    a, b, c = d[p - 1], d[p], d[p + 1]
    curve = a - 2 * b + c
    t = (p + np.where(curve != 0, 0.5 * (a - c) / np.where(curve == 0, 1, curve), 0)) / sr
    out, run, last = [], [t[0]], None
    for k in range(len(p) - 1):
        i, j, period = p[k], p[k + 1], t[k + 1] - t[k]
        plausible = (SHORTEST <= period <= LONGEST and
                     d[i + int(0.3 * (j - i)):i + int(0.7 * (j - i)) + 1].max() < 0.6 * min(d[i], d[j]))
        if plausible and (last is None or 1 / RATIO <= period / last <= RATIO):
            run.append(t[k + 1])
            last = period
            continue
        if len(run) >= MIN_PEAKS:
            out.append(np.array(run))
        run, last = ([t[k], t[k + 1]], period) if plausible else ([t[k + 1]], None)
    if len(run) >= MIN_PEAKS:
        out.append(np.array(run))
    return out


def period_f0(runs, t):
    """F0 of single periods, linear between their midpoints; 0 outside runs."""
    f = np.zeros(len(t))
    for r in runs:
        inside = (t >= r[0]) & (t <= r[-1])
        f[inside] = np.interp(t[inside], (r[1:] + r[:-1]) / 2, 1 / np.diff(r))
    return f


# Lag and delay

def cents(a, b):
    return 1200 * np.log2(a / b)


def lag_evidence(runs, t, f_ref, voiced):
    """Deviation in cents at each lag (rows) of the frames voiced at all of
    them and within 100 cents at one, and how fast their F0 moves."""
    f = np.array([period_f0(runs, t + lag) for lag in LAGS])
    use = voiced & (f > 0).all(0)
    dev = np.abs(cents(np.where(use, f, 1), np.where(use, f_ref, 1)))
    use &= dev.min(0) < 100
    before, after = period_f0(runs, t - 0.005), period_f0(runs, t + 0.005)
    known = use & (before > 0) & (after > 0)
    speed = np.where(known, np.abs(cents(np.where(known, after, 1), np.where(known, before, 1))), 0)
    return dev[:, use], speed[use], use


def best_lag(units):
    """Lag in ms from [(deviations, speeds)], over the faster half of the
    frames: a level contour says nothing about time."""
    dev, speed = np.concatenate([d for d, _ in units], axis=1), np.concatenate([s for _, s in units])
    y = np.median(dev[:, speed > np.median(speed)], axis=1)
    k = int(np.clip(np.argmin(y), 1, len(y) - 2))
    a, b, c = y[k - 1:k + 2]
    return 1000 * (LAGS[k] + 0.5 * (LAGS[1] - LAGS[0]) * (a - c) / (a - 2 * b + c))


def lag_error(units, rng):
    samples = 200 if len(units) < 500 else 40
    return float(np.std([best_lag([units[i] for i in rng.integers(0, len(units), len(units))])
                         for _ in range(samples)]))


def energy_phases(runs, speech, sr):
    """Unit-energy first Fourier component of the squared speech over each
    closure period, and the periods in s."""
    from scipy.signal import butter, sosfiltfilt
    energy = sosfiltfilt(butter(2, 50, "high", fs=sr, output="sos"), speech - speech.mean()) ** 2
    z, periods = [], []
    for r in runs:
        for a, b in zip(r[:-1], r[1:]):
            i, j = int(np.ceil(a * sr)), int(np.ceil(b * sr))
            if j < len(energy) and energy[i:j].sum() > 0:
                turn = np.exp(2j * np.pi * (np.arange(i, j) / sr - a) / (b - a))
                z.append((energy[i:j] * turn).sum() / energy[i:j].sum())
                periods.append(b - a)
    return np.array(z), np.array(periods)


def delay(z, periods):
    """Mean direction of the phases as a time in ms of the median period."""
    return float(np.angle(z.sum()) / (2 * np.pi) * np.median(periods) * 1000)


# Corpora

def items(corpus, cache):
    """[{"speaker", "sex", "wav", "lar", "ref"}]"""
    if corpus == "keele":
        return [{"speaker": u[:2], "sex": d["sex"], "wav": d["speech"], "lar": d["egg"], "ref": d["ref"]}
                for u, d in pc.fetch_keele(cache).items()]
    if corpus == "fda":
        return [{"speaker": d["speaker"], "sex": d["sex"], "wav": d["wav"], "lar": d["lar"], "ref": d["fx"]}
                for d in pc.fetch_fda(cache)]
    kinds = ("MIC", "REF", "LAR")
    by = {}
    for u, found in sorted(pc.ptdb_entries(pc.ptdb_index(cache), kinds).items()):
        if len(found) == len(kinds):
            by.setdefault(u.split("_")[0], []).append(u)
    ids = [us[int(i)] for us in by.values() for i in np.linspace(0, len(us) - 1, PTDB_PER_SPEAKER)]
    return [{"speaker": d["speaker"], "sex": d["sex"], "wav": d["MIC"], "lar": d["LAR"], "ref": d["REF"]}
            for d in pc.fetch_ptdb(cache, kinds, ids).values()]


def measure(job):
    corpus, it = job
    lar, sr = pc.read_fda_lar(it["lar"]) if corpus == "fda" else pc.read_wav(it["lar"])
    speech, speech_sr = pc.read_wav(it["wav"])
    runs = closure_runs(lar, sr)
    if corpus == "fda":
        t = np.arange(0.005, len(speech) / speech_sr, 0.0025)
        f_ref, code = pc.fda_on_grid(pc.fda_sections(it["ref"]), t)
    else:
        t, f_ref, code = (pc.keele_reference if corpus == "keele" else pc.ptdb_reference)(it["ref"])
    dev, speed, use = lag_evidence(runs, t, f_ref, code == "V")
    block = (t[use] // 5).astype(int) if corpus == "keele" else np.zeros(int(use.sum()), int)
    units = [(dev[:, block == k], speed[block == k]) for k in np.unique(block)]
    z, periods = energy_phases(runs, speech, speech_sr)
    return {"speaker": it["speaker"], "sex": it["sex"], "units": units, "z": z, "periods": periods,
            "frames_short": int(100 * len(speech) / speech_sr) - len(t) if corpus == "keele" else 0}


def positions(corpus, measured):
    """{speaker: {"lag_ms", "lag_error_ms", "lag_used_ms", "delay_ms",
    "position_ms", ...}} from measure()'s results."""
    rng = np.random.default_rng(1)
    speakers = {m["speaker"]: m["sex"] for m in measured}
    out = {}
    for s in sorted(speakers):
        own = [m for m in measured if m["speaker"] == s]
        units = [u for m in own for u in m["units"]]
        periods = np.concatenate([m["periods"] for m in own])
        out[s] = {"sex": speakers[s], "recordings": len(own), "units": len(units), "lag_ms": best_lag(units),
                  "lag_error_ms": lag_error(units, rng), "delay_ms": delay(np.concatenate([m["z"] for m in own]), periods),
                  "median_period_ms": float(1000 * np.median(periods))}
        if corpus == "keele":
            out[s]["reference_frames_short"] = own[0]["frames_short"]
    for d in out.values():
        d["lag_used_ms"] = shared_lag(d, out) if corpus == "keele" else d["lag_ms"]
        d["position_ms"] = d["lag_used_ms"] + d["delay_ms"]
    return out


def shared_lag(d, speakers):
    """KEELE's lag for speaker `d`: the mean of the sex, weighted by the
    inverse square of the errors, or its own if frames of the reference are
    missing."""
    if d["reference_frames_short"]:
        return d["lag_ms"]
    same = [v for v in speakers.values() if v["sex"] == d["sex"] and not v["reference_frames_short"]]
    w = np.array([v["lag_error_ms"] ** -2 for v in same])
    return float(np.dot(w, [v["lag_ms"] for v in same]) / w.sum())


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("corpus", nargs="+", choices=CORPORA)
    ap.add_argument("cache", type=Path)
    ap.add_argument("--out", default=pc.POSITIONS)
    ap.add_argument("--jobs", type=int)
    args = ap.parse_args()
    sources = pc.validation_sources("reference_position.py")
    before = {p: pc.sha256(p) for p in sources}
    report = {**pc.header({}, sources), "rule": "position = lag used + delay, ms added to the documented frame time; "
              "see reference_position.py", "corpora": {}}
    for corpus in args.corpus:
        with ProcessPoolExecutor(args.jobs) as ex:
            measured = list(ex.map(measure, [(corpus, it) for it in items(corpus, args.cache)], chunksize=2))
        report["corpora"][corpus] = positions(corpus, measured)
        for s, d in report["corpora"][corpus].items():
            print(f"{corpus:6s}{s:4s} lag {d['lag_ms']:+6.2f} (error {d['lag_error_ms']:.2f}), used {d['lag_used_ms']:+6.2f}; "
                  f"delay {d['delay_ms']:+5.2f}; position {d['position_ms']:+6.2f} ms", flush=True)
    pc.check_sources(before)
    pc.write_report(args.out, report)
    print(f"Report: {args.out}")


if __name__ == "__main__":
    main()
