"""Which octave openphon and Praat report for period-doubled voices.

grid  1,440 synthetic vowels whose even and odd cycles differ in amplitude
      (a) and period (p). A median F0 is short (within 20 % of F), long
      (within 20 % of F/2), other or none.
pvqd  38 sustained vowels of the Perceptual Voice Qualities Database (v4,
      CC BY 4.0, doi:10.17632/9dz247gnyb.4), cut as pvqd_selection.json
      records: openphon's octave against Praat's, by file and by frame.

The grid needs SciPy.

Usage: period_doubling.py grid [--wavs DIR] [--out FILE]
       period_doubling.py pvqd CACHE [--out FILE]
       (both with --voice-report PATH; pvqd also with --cli PATH)
"""
import argparse
import csv
import hashlib
import io
import json
import math
import os
import platform
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import wave
from concurrent.futures import ProcessPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))
EXE = ".exe" if os.name == "nt" else ""
VOICE_REPORT = ROOT / "core/target/release/examples" / f"voice_report{EXE}"
CLI = ROOT / "cli/target/release" / f"openphon{EXE}"
SELECTION = HERE / "pvqd_selection.json"
USER_AGENT = "openphon-validation (period_doubling.py)"
# No OPENPHON_* override reaches the binaries.
ENV = {k: v for k, v in os.environ.items() if not k.startswith("OPENPHON_")}

TRACT = [(700, 80), (1220, 90), (2600, 120), (3500, 160)]
F0S = (100, 150, 220, 300)
MODULATIONS = [(0, 0), (.05, 0), (.1, 0), (.2, 0), (.3, 0), (.5, 0), (.7, 0), (.9, 0),
               (0, .01), (0, .02), (0, .05), (0, .1), (0, .2), (.2, .02), (.5, .05)]
BASES = ("clean", "natural")
SNRS = (None, 30, 20)
RATES = (16000, 25000, 44100, 48000)
OPEN_Q, CLOSE_Q = 0.6, 0.3
FIRST_SEED = 1000
REPORT_OCTAVES = ("short", "long", "other", "none")
TYPES = ("type2", "type1_audible", "type1")
RUN_FRAMES = 5


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


# Grid

def grid_jobs():
    """(name, F, a, p, base, snr_db, rate, seed) in generation order."""
    jobs, seed = [], FIRST_SEED
    for F in F0S:
        for a, p in MODULATIONS:
            for base in BASES:
                for snr in SNRS:
                    for sr in RATES:
                        name = (f"dbl_F{F}_a{int(round(a * 100)):02d}_p{int(round(p * 100)):02d}"
                                f"_{base}_{'inf' if snr is None else snr}_{sr}.wav")
                        jobs.append((name, F, a, p, base, snr, sr, seed))
                        seed += 1
    return jobs


def source(F, a, p, sr, dur, natural, seed):
    n = int(round(dur * sr))
    flow = np.zeros(n + 2)
    rng = np.random.default_rng(seed)
    T = sr / F
    t0, k = 0.0, 0
    while t0 < n:
        P = T * (1 + p / 2) if k % 2 == 0 else T * (1 - p / 2)
        A = (1 - a) if k % 2 else 1.0
        if natural:
            P *= max(0.5, rng.normal(1.0, 0.005))
            A *= max(0.1, rng.normal(1.0, 0.03))
        to, tc = OPEN_Q * P, CLOSE_Q * P
        i = np.arange(math.ceil(t0), min(n + 2, math.floor(t0 + to + tc) + 1))
        tau = i - t0
        v = np.where(tau < to, 0.5 * (1 - np.cos(np.pi * tau / to)),
                     np.where(tau < to + tc, np.cos(0.5 * np.pi * (tau - to) / tc), 0.0))
        flow[i] += A * v
        t0 += P
        k += 1
    return np.diff(flow)[:n]


def tract(x, sr):
    from scipy.signal import lfilter
    for f, bw in TRACT:
        r = math.exp(-math.pi * bw / sr)
        th = 2 * math.pi * f / sr
        x = lfilter([1.0], [1.0, -2 * r * math.cos(th), r * r], x)
    return x


def ground_truth(F, a, p, sr):
    """Subharmonic-to-harmonic ratio in dB of the clean, unfaded signal: the
    spectral maxima near m F/2, summed over odd and over even m."""
    x = tract(source(F, a, p, sr, 1.5, False, 0), sr)
    seg = x[int(0.3 * sr):int(1.2 * sr)]
    n = len(seg)
    nfft = 1 << int(np.ceil(np.log2(8 * n)))
    X = np.abs(np.fft.rfft((seg - seg.mean()) * np.hanning(n), nfft)) ** 2
    df = sr / nfft
    fl = F / 2
    P = []
    for m in range(1, int(np.floor(0.45 * sr / fl)) + 1):
        lo, hi = int(np.ceil((m * fl - F / 8) / df)), int(np.floor((m * fl + F / 8) / df))
        P.append(X[lo:hi + 1].max())
    P = np.array(P)
    return float(10 * np.log10(P[0::2].sum() / P[1::2].sum()))


def ground_truth_type(shr_db):
    return "type2" if shr_db > -10 else ("type1_audible" if shr_db > -20 else "type1")


def render(job):
    """16-bit PCM bytes of one grid file: 1 s, with fades of 50 ms."""
    _, F, a, p, base, snr, sr, seed = job
    x = tract(source(F, a, p, sr, 1.0, base == "natural", seed), sr)
    fade = int(0.05 * sr)
    env = np.ones(len(x))
    env[:fade] = np.linspace(0, 1, fade)
    env[-fade:] = np.linspace(1, 0, fade)
    x = x * env
    if snr is not None:
        rng = np.random.default_rng(seed + 7)
        x = x + rng.normal(0, np.sqrt(np.mean(x ** 2)) * 10 ** (-snr / 20), len(x))
    x = 0.9 * x / np.max(np.abs(x))
    return (np.clip(x, -1, 1) * 32767).astype("<i2").tobytes()


def write_wav(path, pcm, sr):
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(sr)
        w.writeframes(pcm)


def _write_job(job, out):
    path = Path(out) / job[0]
    write_wav(path, render(job), job[6])
    return sha256(path)


def report_octave(f0, short_f0):
    """Reported median F0 against the designed short period."""
    if not np.isfinite(f0):
        return "none"
    if abs(f0 / short_f0 - 1) < 0.2:
        return "short"
    if abs(f0 / (short_f0 / 2) - 1) < 0.2:
        return "long"
    return "other"


def _median(values):
    v = np.array([x for x in values if x is not None and np.isfinite(x)], dtype=float)
    return float(np.median(v)) if len(v) else None


def tool_summary(rows, tool):
    return {"octave": {o: sum(r[tool]["octave"] == o for r in rows) for o in REPORT_OCTAVES},
            "jitter_local_median": _median(r[tool]["jitter_local"] for r in rows),
            "shimmer_local_median": _median(r[tool]["shimmer_local"] for r in rows),
            "n_jitter_defined": sum(np.isfinite(r[tool]["jitter_local"]) for r in rows),
            "n_shimmer_defined": sum(np.isfinite(r[tool]["shimmer_local"]) for r in rows)}


def summarise_grid(rows):
    """Counts and medians by modulation cell, ground-truth type and F."""
    cells = []
    for a, p in MODULATIONS:
        sel = [r for r in rows if (r["a"], r["p"]) == (a, p)]
        shr = [r["shr_gt_db"] for r in sel]
        cells.append({"a": a, "p": p, "n_files": len(sel),
                      "shr_gt_db": {"median": _median(shr), "min": min(shr), "max": max(shr)},
                      "types": {t: sum(r["type"] == t for r in sel) for t in TYPES},
                      "openphon": tool_summary(sel, "openphon"), "praat": tool_summary(sel, "praat")})
    by_type = {}
    for t in TYPES:
        sel = [r for r in rows if r["type"] == t]
        by_type[t] = {"n_files": len(sel), "openphon": tool_summary(sel, "openphon"),
                      "praat": tool_summary(sel, "praat")}
    flat = [r for r in rows if r["a"] == 0 and r["p"] == 0]
    by_type["undoubled"] = {"n_files": len(flat), "openphon": tool_summary(flat, "openphon"),
                            "praat": tool_summary(flat, "praat")}
    by_f0 = {}
    for F in F0S:
        sel = [r for r in rows if r["F"] == F and (r["a"] > 0 or r["p"] > 0)]
        by_f0[str(F)] = {"n_files": len(sel),
                         "openphon": {o: sum(r["openphon"]["octave"] == o for r in sel) for o in REPORT_OCTAVES},
                         "praat": {o: sum(r["praat"]["octave"] == o for r in sel) for o in REPORT_OCTAVES}}
    return {"cells": cells, "by_type": by_type, "by_f0_modulated": by_f0}


# Both tools

def number(value):
    try:
        return float(value)
    except (TypeError, ValueError):
        return float("nan")


def openphon_report(binary, path):
    out = subprocess.run([str(binary), str(path)], check=True, capture_output=True, text=True,
                         env=ENV).stdout
    d = dict(r for r in csv.reader(out.strip().splitlines()[1:]))
    return {k: number(d[k]) for k in ("hnr_db", "jitter_local", "shimmer_local", "median_f0_hz", "n_periods")}


def praat_report(path):
    from voice_quality_check import praat_report as report
    try:
        hnr, jitter, shimmer, median = report(path)
    except Exception:
        hnr = jitter = shimmer = median = float("nan")
    return {"hnr_db": hnr, "jitter_local": jitter, "shimmer_local": shimmer, "median_f0_hz": median}


def _evaluate_grid(args):
    path, F, binary = args
    out = {"openphon": openphon_report(binary, path), "praat": praat_report(path)}
    for tool in out.values():
        tool["octave"] = report_octave(tool["median_f0_hz"], F)
    return out


# PVQD

def ratio_octave(ratio):
    """openphon/Praat F0 ratio within 20 % of 1 (same), 0.5 (low) or 2 (high)."""
    r = np.asarray(ratio, dtype=float)
    out = np.full(r.shape, "other", dtype=object)
    out[np.abs(r - 2) <= 0.4] = "high"
    out[np.abs(r - 0.5) <= 0.1] = "low"
    out[np.abs(r - 1) <= 0.2] = "same"
    out[~np.isfinite(r)] = "none"
    return out


def count_runs(mask, n=RUN_FRAMES):
    """Maximal runs of at least n consecutive true frames."""
    runs, length = 0, 0
    for m in mask:
        length = length + 1 if m else 0
        runs += length == n
    return runs


def score_frames(op_f0, pr_f0):
    """Octave of openphon against Praat on aligned frames both call voiced."""
    op_f0, pr_f0 = np.asarray(op_f0, dtype=float), np.asarray(pr_f0, dtype=float)
    both = (op_f0 > 0) & (pr_f0 > 0)
    cls = ratio_octave(np.where(both, op_f0 / np.where(both, pr_f0, 1), np.nan))
    low, high = cls == "low", cls == "high"
    return {"both_voiced": int(both.sum()), "same": int(np.sum(cls == "same")),
            "low": int(low.sum()), "high": int(high.sum()), "other": int(np.sum(cls == "other")),
            "low_runs": count_runs(low), "high_runs": count_runs(high)}


def pool_frames(per_file):
    keys = ("both_voiced", "same", "low", "high", "other", "low_runs", "high_runs")
    out = {k: sum(f[k] for f in per_file) for k in keys}
    out["same_pct"] = 100 * out["same"] / out["both_voiced"] if out["both_voiced"] else None
    out["files_with_low_frames"] = sum(f["low"] > 0 for f in per_file)
    out["files_with_high_frames"] = sum(f["high"] > 0 for f in per_file)
    out["files_with_low_runs"] = sum(f["low_runs"] > 0 for f in per_file)
    out["files_with_high_runs"] = sum(f["high_runs"] > 0 for f in per_file)
    return out


def download(url, dest, tries=8):
    delay = 5.0
    for _ in range(tries):
        try:
            request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
            with urllib.request.urlopen(request, timeout=180) as r:
                dest.write_bytes(r.read())
            return
        except urllib.error.HTTPError as e:
            if e.code not in (429, 500, 502, 503, 504):
                raise
            wait = float(e.headers.get("Retry-After", delay))
        except (urllib.error.URLError, TimeoutError, OSError):
            wait = delay
        time.sleep(wait)
        delay = min(delay * 2, 120)
    raise RuntimeError(f"{url} failed")


def cut_excerpt(src, start, end):
    """WAV bytes of frames [start, end) of src, PCM copied unchanged."""
    with wave.open(str(src)) as w:
        params = (w.getnchannels(), w.getsampwidth(), w.getframerate())
        w.setpos(start)
        frames = w.readframes(end - start)
    buf = io.BytesIO()
    with wave.open(buf, "wb") as o:
        o.setnchannels(params[0])
        o.setsampwidth(params[1])
        o.setframerate(params[2])
        o.writeframes(frames)
    return buf.getvalue()


def fetch_pvqd(selection, cache):
    """Verified excerpt paths, keyed by recording stem."""
    sources, excerpts = cache / "source", cache / "excerpts"
    sources.mkdir(parents=True, exist_ok=True)
    excerpts.mkdir(parents=True, exist_ok=True)
    out = {}
    for rec in selection["recordings"]:
        ex = rec["excerpt"]
        if ex is None:
            continue
        src = sources / rec["file"]
        if not src.exists() or sha256(src) != rec["sha256"]:
            part = src.with_name(src.name + ".part")
            download(rec["url"], part)
            if sha256(part) != rec["sha256"]:
                part.unlink()
                raise ValueError(f"SHA-256 mismatch for {rec['file']}")
            part.replace(src)
        data = cut_excerpt(src, ex["start_frame"], ex["end_frame"])
        if hashlib.sha256(data).hexdigest() != ex["sha256"]:
            raise ValueError(f"Excerpt SHA-256 mismatch for {rec['file']}")
        path = excerpts / f"{Path(rec['file']).stem}_vowel.wav"
        path.write_bytes(data)
        out[Path(rec["file"]).stem] = path
    return out


def cli_pitch(binary, path):
    out = subprocess.run([str(binary), "pitch", str(path)], check=True, capture_output=True, text=True,
                         env=ENV).stdout
    rows = [line.split(",") for line in out.strip().splitlines()[1:]]
    a = np.array(rows, dtype=float) if rows else np.zeros((0, 2))
    return a[:, 0], a[:, 1]


def _evaluate_pvqd(args):
    import parselmouth
    import gridalign
    path, voice_report, cli = args
    op, pr = openphon_report(voice_report, path), praat_report(path)
    snd = parselmouth.Sound(str(path))
    pitch = snd.to_pitch_ac(time_step=0.01, pitch_floor=75, pitch_ceiling=600)
    pt, pf = np.array(pitch.xs()), pitch.selected_array["frequency"]
    ot, of = cli_pitch(cli, path)
    duration = max(pt[-1], ot[-1]) + gridalign.STEP_S / 2
    _, s, present, _ = gridalign.align_tracks({"praat": (pt, pf), "openphon": (ot, of)}, duration)
    keep = present["praat"] & present["openphon"]
    ratio = op["median_f0_hz"] / pr["median_f0_hz"]
    return {"openphon": op, "praat": pr, "median_f0_ratio": ratio,
            "file_octave": str(ratio_octave([ratio])[0]),
            "frames": score_frames(s["openphon"][keep], s["praat"][keep])}


# Reports

def json_safe(value):
    if isinstance(value, float):
        return value if math.isfinite(value) else None
    if isinstance(value, dict):
        return {k: json_safe(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [json_safe(v) for v in value]
    if isinstance(value, np.integer):
        return int(value)
    if isinstance(value, np.floating):
        return json_safe(float(value))
    return value


def provenance(sources, binaries):
    import parselmouth
    return {"generated_at_utc": datetime.now(timezone.utc).isoformat(),
            "source_sha256": {str(p.relative_to(ROOT)): sha256(p) for p in sources},
            "binary_sha256": {name: sha256(path) for name, path in binaries.items()},
            "reference": {"parselmouth": parselmouth.__version__, "praat": parselmouth.PRAAT_VERSION},
            "environment": {"python": platform.python_version(), "numpy": np.__version__,
                            "platform": f"{platform.system()} {platform.machine()}",
                            "rustc": subprocess.check_output(["rustc", "--version"], text=True).strip()}}


def core_sources():
    return sorted((ROOT / "core/src").glob("*.rs")) + [
        ROOT / "core/Cargo.toml", ROOT / "core/Cargo.lock", ROOT / "core/examples/voice_report.rs",
        HERE / "period_doubling.py", HERE / "voice_quality_check.py"]


BUILD_CORE = "cargo build --locked --release --manifest-path ../core/Cargo.toml --example voice_report"
BUILD_CLI = "cargo build --locked --release --manifest-path ../cli/Cargo.toml"


def require(path, command):
    if not Path(path).is_file():
        raise SystemExit(f"{path} not found; build it with {command}")


def run_grid(args):
    require(args.voice_report, BUILD_CORE)
    import scipy
    sources = core_sources()
    before = {p: sha256(p) for p in sources}
    jobs = grid_jobs()
    keys = sorted({(F, a, p, sr) for _, F, a, p, _, _, sr, _ in jobs})
    with tempfile.TemporaryDirectory(prefix="openphon_period_doubling_") as tmp:
        out = Path(args.wavs) if args.wavs else Path(tmp)
        out.mkdir(parents=True, exist_ok=True)
        with ProcessPoolExecutor(args.jobs) as ex:
            shr = dict(zip(keys, ex.map(ground_truth, *zip(*keys))))
            hashes = list(ex.map(_write_job, jobs, [out] * len(jobs), chunksize=8))
            results = list(ex.map(_evaluate_grid, [(out / j[0], j[1], args.voice_report) for j in jobs],
                                  chunksize=4))
        rows = []
        for (name, F, a, p, base, snr, sr, seed), digest, res in zip(jobs, hashes, results):
            g = shr[(F, a, p, sr)]
            rows.append({"file": name, "F": F, "a": a, "p": p, "base": base, "snr_db": snr, "sr": sr,
                         "seed": seed, "shr_gt_db": round(g, 2), "type": ground_truth_type(g),
                         "audio_sha256": digest, **res})
        if args.wavs:
            with open(out / "manifest.csv", "w", newline="") as f:
                w = csv.writer(f)
                w.writerow(["file", "F", "a", "p", "base", "snr_db", "sr", "shr_gt_db", "type"])
                for r in rows:
                    w.writerow([r["file"], r["F"], r["a"], r["p"], r["base"],
                                "inf" if r["snr_db"] is None else r["snr_db"], r["sr"], r["shr_gt_db"], r["type"]])
    if before != {p: sha256(p) for p in sources}:
        raise RuntimeError("Sources changed during the run; no report written")
    report = {**provenance(sources, {"voice_report": args.voice_report}),
              "scipy": scipy.__version__,
              "scope": "Fresh synthetic signals only",
              "grid": {"f0_hz": F0S, "modulations_a_p": MODULATIONS, "bases": BASES, "snr_db": SNRS,
                       "rates_hz": RATES, "first_seed": FIRST_SEED, "n_files": len(rows)},
              "rules": {"type": "SHR_GT above -10 dB type 2, above -20 dB type 1 audible, otherwise type 1",
                        "octave": "voice-report median F0 within 20 % of F short, of F/2 long, else other; "
                                  "undefined none",
                        "praat": "voice_quality_check.praat_report: median F0 from To Pitch (ac) 75-600 Hz; "
                                 "jitter and shimmer from To PointProcess (cc)"},
              **summarise_grid(rows), "per_file": rows}
    Path(args.out).write_text(json.dumps(json_safe(report), indent=1, allow_nan=False) + "\n")
    print(f"{len(rows)} files; report octave per cell (long of 96), openphon / Praat; "
          "jitter and shimmer medians openphon / Praat")
    for c in report["cells"]:
        o, q = c["openphon"], c["praat"]
        print(f"  a {c['a']:<4} p {c['p']:<4} SHR_GT {c['shr_gt_db']['median']:7.1f} dB  "
              f"long {o['octave']['long']:3d} / {q['octave']['long']:3d}  "
              f"jitter {o['jitter_local_median']:.4f} / {q['jitter_local_median']:.4f}  "
              f"shimmer {o['shimmer_local_median']:.4f} / {q['shimmer_local_median']:.4f}")
    for t, d in report["by_type"].items():
        print(f"  {t} ({d['n_files']}): openphon {d['openphon']['octave']}, Praat {d['praat']['octave']}")
    print(f"Report: {args.out}")


def run_pvqd(args):
    require(args.voice_report, BUILD_CORE)
    require(args.cli, BUILD_CLI)
    sources = core_sources() + sorted((ROOT / "cli/src").glob("*.rs")) + [
        ROOT / "cli/Cargo.toml", ROOT / "cli/Cargo.lock", HERE / "gridalign.py", SELECTION]
    before = {p: sha256(p) for p in sources}
    selection = json.loads(SELECTION.read_text())
    paths = fetch_pvqd(selection, Path(args.cache))
    with ProcessPoolExecutor(args.jobs) as ex:
        jobs = [(p, args.voice_report, args.cli) for p in paths.values()]
        results = dict(zip(paths, ex.map(_evaluate_pvqd, jobs)))
    if before != {p: sha256(p) for p in sources}:
        raise RuntimeError("Sources changed during the run; no report written")
    per_file, excluded = [], []
    for rec in selection["recordings"]:
        stem = Path(rec["file"]).stem
        meta = {"participant": rec["participant"], "file": rec["file"], "sex": rec["sex"],
                "grbas_G_category": rec["grbas_G_category"]}
        if rec["excerpt"] is None:
            excluded.append({**meta, "reason": rec["excluded"]})
            continue
        per_file.append({**meta, "excerpt_sha256": rec["excerpt"]["sha256"],
                         "sample_rate": rec["excerpt"]["sample_rate"], **results[stem]})
    file_octaves = [r["file_octave"] for r in per_file]
    report = {**provenance(sources, {"voice_report": args.voice_report, "cli": args.cli}),
              "corpus": selection["corpus"], "doi": selection["doi"], "licence": selection["licence"],
              "selection_sha256": before[SELECTION],
              "rules": {"file": "openphon/Praat voice-report median F0 within 20 % of 1 same, of 0.5 low, "
                                "of 2 high, else other; undefined none",
                        "frames": "CLI pitch against Praat To Pitch (ac), 10 ms, 75-600 Hz, on the gridalign grid; "
                                  "frames both call voiced, ratio classes as for files; runs of at least "
                                  f"{RUN_FRAMES} consecutive frames",
                        "praat": "voice_quality_check.praat_report"},
              "n_excerpts": len(per_file),
              "files": {o: file_octaves.count(o) for o in ("same", "low", "high", "other", "none")},
              "frames": pool_frames([r["frames"] for r in per_file]),
              "PT051": next(r for r in per_file if r["participant"] == "PT051"),
              "per_file": per_file, "excluded": excluded}
    Path(args.out).write_text(json.dumps(json_safe(report), indent=1, allow_nan=False) + "\n")
    fr = report["frames"]
    print(f"{len(per_file)} excerpts ({len(excluded)} recordings without one)")
    print(f"  files by median F0 ratio: {report['files']}")
    print(f"  frames both voiced {fr['both_voiced']}: same octave {fr['same']} ({fr['same_pct']:.2f} %), "
          f"openphon an octave low {fr['low']} ({fr['files_with_low_frames']} files), "
          f"high {fr['high']} ({fr['files_with_high_frames']} files), other {fr['other']}; "
          f"low runs of {RUN_FRAMES}+ frames {fr['low_runs']} ({fr['files_with_low_runs']} files), "
          f"high runs {fr['high_runs']}")
    for r in per_file:
        f = r["frames"]
        if f["low"] or f["high"] or r["file_octave"] != "same":
            print(f"  {r['participant']:7s} {r['grbas_G_category']:8s} median F0 "
                  f"{r['openphon']['median_f0_hz']:.1f} / {r['praat']['median_f0_hz']:.1f} Hz ({r['file_octave']}); "
                  f"frames low {f['low']}, high {f['high']}, low runs {f['low_runs']}, high runs {f['high_runs']}")
    print(f"Report: {args.out}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = ap.add_subparsers(dest="set", required=True)
    g = sub.add_parser("grid")
    g.add_argument("--wavs", help="keep the generated files and their manifest here")
    g.add_argument("--out", default="period_doubling_grid.json")
    v = sub.add_parser("pvqd")
    v.add_argument("cache", type=Path)
    v.add_argument("--cli", type=Path, default=CLI)
    v.add_argument("--out", default="period_doubling_pvqd.json")
    for p in (g, v):
        p.add_argument("--voice-report", type=Path, default=VOICE_REPORT)
        p.add_argument("--jobs", type=int)
    args = ap.parse_args()
    run_grid(args) if args.set == "grid" else run_pvqd(args)


if __name__ == "__main__":
    main()
