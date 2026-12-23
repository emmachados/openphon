"""Jitter against electroglottograph closures on AVID connected speech.

AVID, the Aalto Vocal Intensity Database (CC BY 4.0,
https://zenodo.org/records/10524873), holds speech and EGG at 44.1 kHz. The
raw recordings of ten speakers, or of all with --all, are read from the
archive by HTTP range requests into CACHE. Up to 40 stretches of 1 to 8 s per
speaker, between EGG pauses, are scored for Praat and for voice_report builds.
--matched-span also scores the span common to all (matched_span.py); builds up
to rc.5 need pulse_output.patch for it. Needs SciPy.

Usage: egg_check.py CACHE [--all] --method NAME=VOICE_REPORT [--method ...]
                    [--matched-span]
"""
import argparse
from concurrent.futures import ProcessPoolExecutor
import csv
import io
import json
import re
import statistics as st
import struct
import subprocess
import sys
import time
import urllib.request
import wave
import zlib
from pathlib import Path

import numpy as np
import parselmouth
from parselmouth.praat import call
from scipy.signal import butter, sosfiltfilt

sys.path.insert(0, str(Path(__file__).parent))
import matched_span as ms  # noqa: E402

URL = "https://zenodo.org/api/records/10524873/files/AVID.zip/content"
EGG_CHANNEL = 1
SPEAKERS_PER_SEX = 5
STRETCHES_PER_SPEAKER = 40
MIN_SPEAKER_AGREEMENT = 0.5


# Fetching

def _get(a, b):
    r = urllib.request.Request(URL, headers={"Range": f"bytes={a}-{b}"})
    return urllib.request.urlopen(r, timeout=30)


def _archive_index():
    """(name, compressed size, size, local header offset, method) of every
    entry, from the zip's central directory."""
    with _get(0, 0) as f:
        size = int(f.headers["Content-Range"].split("/")[1])
    tail = _get(size - 65536 - 22, size - 1).read()
    e = tail[tail.rfind(b"PK\x05\x06"):]
    n, cs, co = (struct.unpack("<H", e[10:12])[0], struct.unpack("<I", e[12:16])[0],
                 struct.unpack("<I", e[16:20])[0])
    if 0xFFFFFFFF in (cs, co) or n == 0xFFFF:
        j = tail.rfind(b"PK\x06\x07")
        z64 = struct.unpack("<Q", tail[j + 8:j + 16])[0]
        z = _get(z64, z64 + 55).read()
        cs, co = struct.unpack("<Q", z[40:48])[0], struct.unpack("<Q", z[48:56])[0]
    cd = _get(co, co + cs - 1).read()
    out, p = [], 0
    while p < len(cd) and cd[p:p + 4] == b"PK\x01\x02":
        method = struct.unpack("<H", cd[p + 10:p + 12])[0]
        csz, usz = struct.unpack("<II", cd[p + 20:p + 28])
        nl, el, cl = struct.unpack("<HHH", cd[p + 28:p + 34])
        off = struct.unpack("<I", cd[p + 42:p + 46])[0]
        name = cd[p + 46:p + 46 + nl].decode("utf-8", "replace")
        extra, q = cd[p + 46 + nl:p + 46 + nl + el], 0
        while q + 4 <= len(extra):
            hid, hl = struct.unpack("<HH", extra[q:q + 4])
            if hid == 1:
                vals, k = extra[q + 4:q + 4 + hl], 0
                if usz == 0xFFFFFFFF:
                    usz = struct.unpack("<Q", vals[k:k + 8])[0]; k += 8
                if csz == 0xFFFFFFFF:
                    csz = struct.unpack("<Q", vals[k:k + 8])[0]; k += 8
                if off == 0xFFFFFFFF:
                    off = struct.unpack("<Q", vals[k:k + 8])[0]
            q += 4 + hl
        if not name.startswith("__MACOSX"):
            out.append((name, csz, usz, off, method))
        p += 46 + nl + el + cl
    return out


def _data_start(off):
    lh = _get(off, off + 29).read()
    nl, el = struct.unpack("<HH", lh[26:30])
    return off + 30 + nl + el


def fetch(cache, every=False):
    """Raw recordings of the chosen speakers in CACHE, with their sexes; all
    51 recordings of the 50 speakers with `every`."""
    cache.mkdir(parents=True, exist_ok=True)
    chosen_file = cache / ("chosen_all.json" if every else "chosen.json")
    if chosen_file.exists():
        chosen = json.loads(chosen_file.read_text())
    else:
        index = _archive_index()
        meta = next(e for e in index if e[0].endswith("Metadata_with_labels_SENT.csv"))
        start = _data_start(meta[3])
        data = _get(start, start + meta[1] - 1).read()
        text = zlib.decompress(data, -15) if meta[4] == 8 else data
        sex = {r["Speaker_ID"]: r["Gender"]
               for r in csv.DictReader(io.StringIO(text.decode("utf-8", "replace")))}
        raw = [e for e in index if "/Repository 1/" in e[0] and e[0].lower().endswith(".wav")]
        num = lambda e: int(re.search(r"Spk(\d+)_", e[0]).group(1))
        chosen = []
        for s in ("Female", "Male"):
            mine = sorted((e for e in raw if sex.get(str(num(e))) == s), key=lambda e: (num(e), e[0]))
            for e in mine if every else mine[:SPEAKERS_PER_SEX]:
                chosen.append(list(e) + [s])
        chosen_file.write_text(json.dumps(chosen))
    for name, csz, usz, off, method, _ in chosen:
        dst = cache / Path(name).name
        if dst.exists() and dst.stat().st_size == usz:
            continue
        start, part = _data_start(off), cache / (Path(name).name + ".deflate")
        while (part.stat().st_size if part.exists() else 0) < csz:
            have = part.stat().st_size if part.exists() else 0
            try:
                with _get(start + have, start + csz - 1) as f, open(part, "ab") as o:
                    for chunk in iter(lambda: f.read(1 << 20), b""):
                        o.write(chunk)
            except OSError as e:
                print(f"{dst.name}: retrying after {type(e).__name__}", flush=True)
                time.sleep(3)
        with open(part, "rb") as i, open(dst, "wb") as o:
            d = zlib.decompressobj(-15)
            for chunk in iter(lambda: i.read(1 << 22), b""):
                o.write(d.decompress(chunk))
            o.write(d.flush())
        part.unlink()
        if dst.stat().st_size != usz:
            raise SystemExit(f"{dst.name}: size {dst.stat().st_size}, expected {usz}")
    return [(cache / Path(c[0]).name, c[5]) for c in chosen]


# Reference closures

def read_stereo(path):
    w = wave.open(str(path))
    sr, ch, sw = w.getframerate(), w.getnchannels(), w.getsampwidth()
    x = np.frombuffer(w.readframes(w.getnframes()), dtype={2: "<i2", 4: "<i4"}[sw])
    return (x.astype(float) / (2 ** (8 * sw - 1))).reshape(-1, ch).T, sr


def write_mono(path, x, sr):
    w = wave.open(str(path), "wb")
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(sr)
    w.writeframes((np.clip(x, -1, 1) * 32767).round().astype("<i2").tobytes())
    w.close()


def egg_f0(egg, sr, t0):
    pitch = parselmouth.Sound(egg, sampling_frequency=sr, start_time=t0).to_pitch_ac(
        time_step=0.005, pitch_floor=60, pitch_ceiling=600)
    return pitch.xs(), pitch.selected_array["frequency"]


def closures(egg, sr, times, f0):
    """One dEGG peak per expected period in voiced frames, and the filtered
    EGG."""
    y = sosfiltfilt(butter(2, 40, "highpass", fs=sr, output="sos"), egg)
    d = np.gradient(y)
    if np.percentile(d, 99.9) < np.percentile(-d, 99.9):
        d = -d
    t = np.arange(len(d)) / sr
    f_at = np.interp(t, times, f0, left=0, right=0)
    voiced = np.interp(t, times, (f0 > 0).astype(float), left=0, right=0) > 0.99
    vidx, out, i = np.flatnonzero(voiced), [], 1
    while i < len(d) - 1:
        if not voiced[i]:
            k = np.searchsorted(vidx, i)
            if k >= len(vidx):
                break
            i = int(vidx[k])
            continue
        T = sr / f_at[i]
        j = i + int(np.argmax(d[i:min(len(d) - 1, int(i + T))]))
        a, b, c = d[j - 1], d[j], d[j + 1]
        den = a - 2 * b + c
        out.append((j + (0.5 * (a - c) / den if den < 0 else 0.0)) / sr)
        i = j + int(0.5 * T)
    return np.array(sorted(set(out))), y


def midpoint_crossings(y, sr, ref):
    """Where the EGG crosses the midpoint of its levels 0.4 ms either side of
    each reference closure."""
    out, w = [], int(round(0.0004 * sr))
    for t in ref:
        j = int(round(t * sr))
        if j - w < 0 or j + w >= len(y):
            continue
        seg = y[j - w:j + w + 1]
        mid = 0.5 * (seg[0] + seg[-1])
        k = np.where((seg[:-1] - mid) * (seg[1:] - mid) <= 0)[0]
        if len(k) == 0:
            continue
        k = k[np.argmin(abs(k - w))]
        den = seg[k + 1] - seg[k]
        out.append((j - w + k + ((mid - seg[k]) / den if den != 0 else 0.0)) / sr)
    return np.array(out)


def jitter_from_times(t):
    """Jitter (local) of closure times, with Praat's period floor, ceiling and
    maximum period factor."""
    p = np.diff(t)
    keep = (p >= 1e-4) & (p <= 0.02)
    diffs = [abs(p[k + 1] - p[k]) for k in range(len(p) - 1)
             if keep[k] and keep[k + 1] and max(p[k] / p[k + 1], p[k + 1] / p[k]) <= 1.3]
    return (np.mean(diffs) / np.mean(p[keep])) if diffs and keep.any() else None


def f0_agreement(t, times, f0):
    """Relative difference of each closure period from the EGG's F0."""
    p = np.diff(t)
    fm = np.interp(t[:-1] + p / 2, times, f0, left=0, right=0)
    ok = (p <= 0.02) & (fm > 0)
    return np.abs(1 / p[ok] - fm[ok]) / fm[ok]


def openphon_jitter(binary, path, pulses=None):
    args = [str(binary), str(path)] + ([str(pulses)] if pulses is not None else [])
    out = subprocess.run(args, capture_output=True, text=True, check=True).stdout
    for line in out.splitlines():
        if line.startswith("jitter_local,"):
            return float(line.split(",")[1])


def rank(v):
    r = np.empty(len(v)); r[np.argsort(v)] = np.arange(len(v)); return r


def recording(path, sex, methods, work, matched=False):
    """Stretches of one raw recording: rows, closure-period agreements and
    midpoint offsets, and a line for the log."""
    x, sr = read_stereo(path)
    speech, egg = x[1 - EGG_CHANNEL], x[EGG_CHANNEL]
    start = 5 * sr
    times, f0 = egg_f0(egg[start:], sr, start / sr)
    g, y = closures(egg, sr, times, f0)
    g = g[g >= start / sr]
    agree = f0_agreement(g, times, f0)
    if np.mean(agree < 0.05) < MIN_SPEAKER_AGREEMENT:
        return [], [], [], (f"{path.name} ({sex}): left out, closure periods within 5 % of the "
                            f"EGG F0 in {np.mean(agree < 0.05):.1%}")
    lvl = midpoint_crossings(y, sr, g)
    j = np.clip(np.searchsorted(g, lvl), 1, len(g) - 1)
    near = np.where(np.abs(g[j] - lvl) < np.abs(g[j - 1] - lvl), g[j], g[j - 1])
    off = lvl - near
    v = np.interp(np.arange(len(egg)) / sr, times, (f0 > 0).astype(float),
                  left=0, right=0) > 0.5
    idx = np.flatnonzero(v[start:]) + start
    spans, a = [], idx[0] if len(idx) else None
    for i0, i1 in zip(idx[:-1], idx[1:]):
        if i1 - i0 > 0.3 * sr:
            spans.append((a, i0)); a = i1
    if a is not None:
        spans.append((a, idx[-1]))
    spans = [(max(0, a - int(0.1 * sr)), min(len(egg), b + int(0.1 * sr)))
             for a, b in spans if sr <= b - a <= 8 * sr]
    step = max(1, len(spans) // STRETCHES_PER_SPEAKER)
    rows = []
    for k, (a, b) in enumerate(spans[::step][:STRETCHES_PER_SPEAKER]):
        out = work / f"{path.stem}_{k}.wav"
        write_mono(out, speech[a:b], sr)
        tg = g[(g >= a / sr) & (g < b / sr)]
        snd = parselmouth.Sound(str(out))
        pp = call([snd, snd.to_pitch_cc(pitch_floor=75, pitch_ceiling=600)],
                  "To PointProcess (cc)")
        ac = f0_agreement(tg, times, f0)
        row = {"stretch": out.stem, "speaker": path.stem, "ref": jitter_from_times(tg),
               "agree": float(np.mean(ac < 0.05)) if len(ac) else 0.0,
               "Praat": call(pp, "Get jitter (local)", 0, 0, 1e-4, 0.02, 1.3)}
        pulses = {n: work / f"{out.stem}.{n}.pulses.csv" for n in methods} if matched else {}
        row.update({n: openphon_jitter(b, out, pulses.get(n)) for n, b in methods.items()})
        if matched:
            pts = np.array([call(pp, "Get time from index", i + 1)
                            for i in range(call(pp, "Get number of points"))])
            trains = {}
            for n, f in pulses.items():
                if not f.exists():
                    raise SystemExit(f"{n}: the build wrote no pulse times; --matched-span needs a "
                                     "voice_report that takes a second path "
                                     "(validation/pulse_output.patch for older builds)")
                trains[n] = ms.read_pulses(f)
                f.unlink()
            # The stretch, its pulses and Praat's points start at sample a.
            row["matched"] = ms.unit(tg - a / sr, pts, trains)
        rows.append(row)
    return (rows, list(agree), list(np.abs(off - np.median(off))),
            f"{path.name} ({sex}): {len(g)} closures, {len(spans)} stretches")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("cache", type=Path)
    ap.add_argument("--method", action="append", required=True,
                    help="NAME=path of a voice_report build")
    ap.add_argument("--all", action="store_true", help="every recording, not five speakers per sex")
    ap.add_argument("--matched-span", action="store_true",
                    help="also score jitter on the span common to the reference and every method")
    args = ap.parse_args()
    methods = dict(m.split("=", 1) for m in args.method)
    names = ["Praat"] + list(methods)
    work = args.cache / "stretches"
    work.mkdir(parents=True, exist_ok=True)

    rows, agree_all, offsets_all = [], [], []
    chosen = fetch(args.cache, args.all)
    # parselmouth calls are not shared between threads.
    with ProcessPoolExecutor() as ex:
        for r, a, o, line in ex.map(recording, *zip(*[(p, s, methods, work, args.matched_span)
                                                      for p, s in chosen])):
            rows += r; agree_all += a; offsets_all += o
            print(line, flush=True)

    fa, da = np.array(agree_all), np.array(offsets_all)
    print(f"Recordings kept: {len(set(r['speaker'] for r in rows))} of {len(chosen)}")
    print(f"Closure periods within 5 % of the EGG's own F0: {np.mean(fa < 0.05):.1%} of {len(fa)}")
    print(f"Midpoint crossings within 0.25 ms of the closures (after their median offset): "
          f"{np.mean(da < 0.00025):.1%} of {len(da)}")
    rows = [r for r in rows if r["ref"] and all(r[n] is not None and r[n] == r[n] for n in names)]

    def summary(sel, title):
        print(f"{title}: {len(sel)} stretches, reference jitter median "
              f"{st.median(r['ref'] for r in sel):.5f}")
        for n in names:
            e = [(r[n] - r["ref"]) / r["ref"] for r in sel]
            rho = np.corrcoef(rank(np.array([r[n] for r in sel])),
                              rank(np.array([r["ref"] for r in sel])))[0, 1]
            print(f"  {n}: median error {st.median(e):+.1%}, median |error| "
                  f"{st.median(abs(x) for x in e):.1%}, rank correlation {rho:.3f}")

    summary(rows, "All stretches")
    summary([r for r in rows if r["agree"] >= 0.95],
            "Stretches whose closure periods agree with the EGG F0 in at least 95 %")
    meds = {n: [] for n in names}
    for spk in sorted(set(r["speaker"] for r in rows)):
        sel = [r for r in rows if r["speaker"] == spk]
        for n in names:
            meds[n].append(st.median((r[n] - r["ref"]) / r["ref"] for r in sel))
    for n in names:
        print(f"  per-recording median errors, {n}: {min(meds[n]):+.0%} to {max(meds[n]):+.0%}; "
              f"above the reference in {sum(m > 0 for m in meds[n])} of {len(meds[n])}")
    if args.matched_span:
        matched = [r for r in rows if r["matched"]["ref"] and all(r["matched"][n] is not None for n in names)]

        def summary_matched(sel, title):
            kept = lambda n: (sum(r["matched"]["kept"][n][0] for r in sel),  # noqa: E731
                              sum(r["matched"]["kept"][n][1] for r in sel))
            shares = ", ".join(f"{n} {100 * kept(n)[0] / max(1, kept(n)[1]):.1f}%" for n in ["ref"] + names)
            check = max(abs(r["matched"]["praat_full"] - r["Praat"]) for r in sel)
            print(f"{title}, matched span: {len(sel)} stretches, reference jitter median "
                  f"{st.median(r['matched']['ref'] for r in sel):.5f} (full span {st.median(r['ref'] for r in sel):.5f}); "
                  f"periods kept {shares}; Praat rule against Get jitter, largest difference {check:.1e}")
            for n in names:
                e = [(r["matched"][n] - r["matched"]["ref"]) / r["matched"]["ref"] for r in sel]
                rho = np.corrcoef(rank(np.array([r["matched"][n] for r in sel])),
                                  rank(np.array([r["matched"]["ref"] for r in sel])))[0, 1]
                print(f"  {n}: median error {st.median(e):+.1%}, median |error| "
                      f"{st.median(abs(x) for x in e):.1%}, rank correlation {rho:.3f}")

        summary_matched(matched, "All stretches")
        summary_matched([r for r in matched if r["agree"] >= 0.95],
                        "Stretches whose closure periods agree with the EGG F0 in at least 95 %")
        meds = {n: [] for n in names}
        for spk in sorted(set(r["speaker"] for r in matched)):
            sel = [r for r in matched if r["speaker"] == spk]
            for n in names:
                meds[n].append(st.median((r["matched"][n] - r["matched"]["ref"]) / r["matched"]["ref"] for r in sel))
        for n in names:
            print(f"  matched span, per-recording median errors, {n}: {min(meds[n]):+.0%} to {max(meds[n]):+.0%}; "
                  f"above the reference in {sum(m > 0 for m in meds[n])} of {len(meds[n])}")


if __name__ == "__main__":
    main()
