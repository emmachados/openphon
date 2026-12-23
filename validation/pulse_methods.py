"""Jitter and shimmer of Praat and of voice_report builds against known values
and, with --public, of each build against Praat on the public recordings.

Reads the signals that core/tests/pulse_signals.rs writes, each set with its
truth.csv. The results are in "Glottal pulses by waveform matching" of
docs/VALIDATION.md.

Usage: pulse_methods.py SIGNALS --method NAME=VOICE_REPORT [--method ...]
                        [--public]
"""
import argparse
import csv
import os
import statistics as st
import subprocess
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import parselmouth
from parselmouth.praat import call

HERE = Path(__file__).parent
PUBLIC = HERE / "wavs" / "public"
CONNECTED = ["flat_a", "flat_a_snr30", "flat_a_snr20", "glide_a", "flat_moving",
             "glide_moving", "glide_moving_snr30", "glide_moving_snr20",
             "glide_moving_snr10", "glide_moving_chunks"]


def praat_report(path):
    """Praat's jitter, shimmer and period count with the Voice report
    defaults, on the cross-correlation point process."""
    snd = parselmouth.Sound(str(path))
    pp = call([snd, snd.to_pitch_cc(pitch_floor=75, pitch_ceiling=600)],
              "To PointProcess (cc)")
    return {"jitter_local": call(pp, "Get jitter (local)", 0, 0, 1e-4, 0.02, 1.3),
            "shimmer_local": call([snd, pp], "Get shimmer (local)", 0, 0, 1e-4,
                                  0.02, 1.3, 1.6),
            "n_periods": call(pp, "Get number of periods", 0, 0, 1e-4, 0.02, 1.3)}


def openphon_report(binary, path):
    out = subprocess.run([str(binary), str(path)], capture_output=True,
                         text=True, check=True).stdout
    rows = (line.split(",", 1) for line in out.splitlines()[1:])
    return {k: float(v) for k, v in rows}


def reports(methods, files):
    """{method: [report per file]}, Praat first."""
    out = {"Praat": [praat_report(f) for f in files]}
    with ThreadPoolExecutor(os.cpu_count()) as ex:
        for name, binary in methods.items():
            out[name] = list(ex.map(lambda f, b=binary: openphon_report(b, f), files))
    return out


def truth_rows(directory, keep):
    rows = [r for r in csv.DictReader(open(directory / "truth.csv")) if keep(r)]
    return [directory / r["file"] for r in rows], rows


def errors(values, truth):
    return [(v - t) / t for v, t in zip(values, truth)]


def print_errors(title, files, truth, key, methods):
    reps = reports(methods, files)
    cells = []
    for name in reps:
        e = errors([r[key] for r in reps[name]], truth)
        cells.append(f"{name} {st.median(e):+.1%} (worst {max(abs(v) for v in e):.1%})")
    print(f"{title}, {len(files)} signals: " + "; ".join(cells))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("signals", type=Path)
    ap.add_argument("--method", action="append", required=True,
                    help="NAME=path of a voice_report build")
    ap.add_argument("--public", action="store_true")
    args = ap.parse_args()
    methods = dict(m.split("=", 1) for m in args.method)

    print("Median error against the true value (worst absolute error)")
    s = args.signals
    for name, key, keep in [
        ("jitter, pulse trains", "jitter_local", lambda r: float(r["jitter_in"]) > 0),
        ("shimmer, pulse trains", "shimmer_local", lambda r: float(r["shimmer_in"]) > 0),
    ]:
        files, rows = truth_rows(s / "pulse_trains", keep)
        print_errors(name, files, [float(r["true_" + key.split("_")[0]]) for r in rows],
                     key, methods)
    for name, key, keep in [
        ("jitter, vowels /a i u/", "jitter_local", lambda r: float(r["jitter_in"]) > 0),
        ("shimmer, vowels /a i u/", "shimmer_local", lambda r: float(r["shimmer_in"]) > 0),
    ]:
        files, rows = truth_rows(s / "vowels", keep)
        print_errors(name, files, [float(r["true_" + key.split("_")[0]]) for r in rows],
                     key, methods)
    for cond in CONNECTED:
        files, rows = truth_rows(s / "connected",
                                 lambda r, c=cond: r["cond"] == c and float(r["jitter_in"]) > 0)
        print_errors(f"jitter, connected {cond}", files,
                     [float(r["true_jitter"]) for r in rows], "jitter_local", methods)

    if args.public:
        files = sorted(PUBLIC.glob("*.wav"))
        reps = reports(methods, files)
        print(f"\nPublic recordings ({len(files)}): median difference from Praat (quartiles)")
        for name in methods:
            cells = []
            for key in ("jitter_local", "shimmer_local", "n_periods"):
                pairs = [(o[key], p[key]) for o, p in zip(reps[name], reps["Praat"])
                         if p[key] == p[key] and p[key]]
                d = sorted((o - p) / p for o, p in pairs)
                cells.append(f"{key} {st.median(d):+.1%} "
                             f"({d[len(d) // 4]:+.1%}, {d[3 * len(d) // 4]:+.1%})")
            print(f"  {name}: " + "; ".join(cells))


if __name__ == "__main__":
    main()
