"""Jitter against EGG or laryngograph closures, and shimmer against Praat,
on corpora of paired speech and EGG files.

Corpora: ptdb (PTDB-TUG, the first 30 sentences of each speaker), svd_vowel
and svd_phrase (Saarbrücken Voice Database, /a/ at normal pitch or the
sentence, nine groups) and keele (KEELE, by sentence). pitch_corpora.py gives
the licences. Closures come from egg_check.py. A file is kept when it has 30
closures or more and 90 % of its periods lie within 5 % of the EGG's F0;
--threshold adds other values. --matched-span also scores the span common to
all (matched_span.py); builds up to rc.5 need pulse_output.patch for it.
Needs SciPy.

Usage: egg_corpora.py CORPUS CACHE --method NAME=VOICE_REPORT [...]
                      [--threshold 0.8] [--matched-span]
"""
import argparse
import io
import json
import statistics as st
import struct
import subprocess
import time
import unicodedata
import urllib.error
import urllib.request
import wave
import zipfile
import zlib
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
import parselmouth
from parselmouth.praat import call

import sys

sys.path.insert(0, str(Path(__file__).parent))
import egg_check as ec  # noqa: E402
import matched_span as ms  # noqa: E402

PTDB = "https://www2.spsc.tugraz.at/databases/PTDB-TUG/SPEECH_DATA_ZIPPED.zip"
SVD_RECORD = "https://zenodo.org/api/records/16874898"
SVD_GROUPS = ["healthy.zip", "Rekurrensparese.zip", "Hyperfunktionelle Dysphonie.zip",
              "Laryngitis.zip", "Funktionelle Dysphonie.zip", "Dysphonie.zip",
              "Psychogene Dysphonie.zip", "Kontaktpachydermie.zip", "Reinke Ödem.zip"]
KEELE = "https://zenodo.org/records/3920591/files/KEELE.zip?download=1"


# Remote zips

def get(url, a=None, b=None, tries=12):
    delay = 5.0
    for _ in range(tries):
        try:
            headers = {"Range": f"bytes={a}-{b}"} if a is not None else {}
            with urllib.request.urlopen(urllib.request.Request(url, headers=headers),
                                        timeout=120) as f:
                return f.read(), f.headers
        except urllib.error.HTTPError as e:
            if e.code not in (429, 500, 502, 503, 504):
                raise
            wait = float(e.headers.get("Retry-After", delay))
        except (urllib.error.URLError, TimeoutError, OSError):
            wait = delay
        time.sleep(wait)
        delay = min(delay * 2, 300)
    raise RuntimeError(f"{url} {a}-{b} failed")


def index(url):
    """(name, compressed size, size, local header offset, method) of every
    entry, from the central directory."""
    _, h = get(url, 0, 0)
    size = int(h["Content-Range"].split("/")[1])
    tail, _ = get(url, max(0, size - 65536 - 22), size - 1)
    e = tail[tail.rfind(b"PK\x05\x06"):]
    n, cs, co = (struct.unpack("<H", e[10:12])[0], struct.unpack("<I", e[12:16])[0],
                 struct.unpack("<I", e[16:20])[0])
    if 0xFFFFFFFF in (cs, co) or n == 0xFFFF:
        j = tail.rfind(b"PK\x06\x07")
        z64 = struct.unpack("<Q", tail[j + 8:j + 16])[0]
        z, _ = get(url, z64, z64 + 55)
        cs, co = struct.unpack("<Q", z[40:48])[0], struct.unpack("<Q", z[48:56])[0]
    cd, _ = get(url, co, co + cs - 1)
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
                v, k = extra[q + 4:q + 4 + hl], 0
                if usz == 0xFFFFFFFF:
                    usz = struct.unpack("<Q", v[k:k + 8])[0]; k += 8
                if csz == 0xFFFFFFFF:
                    csz = struct.unpack("<Q", v[k:k + 8])[0]; k += 8
                if off == 0xFFFFFFFF:
                    off = struct.unpack("<Q", v[k:k + 8])[0]
            q += 4 + hl
        if not name.startswith("__MACOSX"):
            out.append((name, csz, usz, off, method))
        p += 46 + nl + el + cl
    return out


def fetch_entries(url, entries, dst_of, gap=8 << 20, block=256 << 20):
    """Selected entries in merged range blocks; existing files are kept."""
    todo = [e for e in sorted(entries, key=lambda e: e[3])
            if not (dst_of(e[0]).exists() and dst_of(e[0]).stat().st_size == e[2])]
    blocks, cur, cur_end = [], [], 0
    for e in todo:
        end = e[3] + 30 + len(e[0].encode()) + 1024 + e[1]
        if cur and (e[3] - cur_end > gap or end - cur[0][3] > block):
            blocks.append(cur); cur = []
        if not cur:
            cur_end = end
        cur.append(e); cur_end = max(cur_end, end)
    if cur:
        blocks.append(cur)
    for blk in blocks:
        a = blk[0][3]
        b = max(e[3] + 30 + len(e[0].encode()) + 1024 + e[1] for e in blk)
        data, _ = get(url, a, b)
        for name, csz, usz, off, method in blk:
            p = off - a
            nl, el = struct.unpack("<HH", data[p + 26:p + 30])
            raw = data[p + 30 + nl + el:p + 30 + nl + el + csz]
            out = zlib.decompress(raw, -15) if method == 8 else raw
            assert len(out) == usz, name
            d = dst_of(name)
            d.parent.mkdir(parents=True, exist_ok=True)
            d.write_bytes(out)


# Readers

def read_wav(path):
    w = wave.open(str(path))
    x = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(float) / 32768
    if w.getnchannels() > 1:
        x = x.reshape(-1, w.getnchannels())[:, 0]
    return x, w.getframerate()


def read_nsp(path):
    """Kay CSL .nsp: a FORM/DS16 container of chunks (id, little-endian length,
    data padded to even length). HEDR holds the rate at byte 20, SDA_ the
    16-bit samples."""
    b = Path(path).read_bytes()
    assert b[:4] == b"FORM" and b[4:8] == b"DS16"
    p, chunks = 12, {}
    while p + 8 <= len(b):
        cid, n = b[p:p + 4], struct.unpack("<I", b[p + 4:p + 8])[0]
        chunks[cid] = b[p + 8:p + 8 + n]
        p += 8 + n + (n & 1)
    sr = struct.unpack("<I", chunks[b"HEDR"][20:24])[0]
    data = next(v for k, v in chunks.items() if k.startswith(b"SD"))
    return np.frombuffer(data, dtype="<i2").astype(float) / 32768, sr


# Corpora

def prepare(corpus, cache):
    """(group, name, speech path, EGG path, reader) for every pair."""
    if corpus == "ptdb":
        root = cache / "ptdb"
        idx = index(PTDB)
        by = {}
        for e in idx:
            p = Path(e[0])
            if p.suffix == ".wav" and p.parent.parent.name in ("MIC", "LAR"):
                by.setdefault((p.parent.name, p.parent.parent.name), []).append(e)
        want = [e for es in by.values() for e in sorted(es, key=lambda e: e[0])[:30]]
        fetch_entries(PTDB, want, lambda n: root / Path(n).parent.name / Path(n).name)
        for spk in sorted(root.iterdir()):
            for lar in sorted(spk.glob("lar_*.wav")):
                mic = lar.with_name("mic_" + lar.name[4:])
                if mic.exists():
                    yield spk.name, lar.stem[4:], mic, lar, read_wav
    elif corpus.startswith("svd"):
        root = cache / "svd"
        files, _ = get(SVD_RECORD)
        links = {unicodedata.normalize("NFC", f["key"]): f["links"]["self"]
                 for f in json.loads(files)["files"]}
        for g in SVD_GROUPS:
            url = links[unicodedata.normalize("NFC", g)]
            tag = g[:-4].replace(" ", "_")
            sel = [e for e in index(url)
                   if e[0].endswith(("-a_n.nsp", "-a_n-egg.egg", "-phrase.nsp", "-phrase-egg.egg"))]
            fetch_entries(url, sel, lambda n, t=tag: root / t / Path(n).name)
        kind = "a_n" if corpus == "svd_vowel" else "phrase"
        for grp in sorted(root.iterdir()):
            for sp in sorted(grp.glob(f"*-{kind}.nsp")):
                eg = sp.with_name(sp.name.replace(".nsp", "-egg.egg"))
                if eg.exists():
                    yield grp.name, sp.stem, sp, eg, read_nsp
    elif corpus == "keele":
        root = cache / "keele"
        if not root.exists():
            data, _ = get(KEELE)
            with zipfile.ZipFile(io.BytesIO(data)) as z:
                for name in z.namelist():
                    p = Path(name)
                    if p.name not in ("signal.wav", "laryngograph.wav", "_metadata.json") or len(p.parts) < 3:
                        continue
                    content = z.read(name)
                    if p.name == "_metadata.json":
                        (root / "meta").mkdir(parents=True, exist_ok=True)
                        (root / "meta" / f"{p.parent.name}.json").write_bytes(content)
                        continue
                    (root / "raw" / p.parent.name).mkdir(parents=True, exist_ok=True)
                    (root / "raw" / p.parent.name / p.name).write_bytes(content)
            for meta in sorted((root / "meta").glob("*.json")):
                spk = meta.stem
                x, sr = read_wav(root / "raw" / spk / "signal.wav")
                lx, _ = read_wav(root / "raw" / spk / "laryngograph.wav")
                for k, seg in enumerate(json.loads(meta.read_text())["transcription"]):
                    a, b = seg["begin"], seg["end"]
                    if b - a < sr:
                        continue
                    for tag, sig in (("mic", x), ("lar", lx)):
                        out = root / "sentences" / spk / f"{tag}_{spk}_{k}.wav"
                        out.parent.mkdir(parents=True, exist_ok=True)
                        ec.write_mono(out, sig[a:b], sr)
        for spk in sorted((root / "sentences").iterdir()):
            for lar in sorted(spk.glob("lar_*.wav")):
                yield spk.name, lar.stem[4:], lar.with_name("mic_" + lar.name[4:]), lar, read_wav


# Evaluation

def openphon_report(binary, path, pulses=None):
    args = [str(binary), str(path)] + ([str(pulses)] if pulses is not None else [])
    out = subprocess.run(args, capture_output=True, text=True).stdout
    d = dict(line.split(",", 1) for line in out.splitlines()[1:])
    return float(d["jitter_local"]), float(d["shimmer_local"])


def matched_unit(g, pp, pulse_files):
    """Matched-span figures of one file (validation/matched_span.py)."""
    pts = np.array([call(pp, "Get time from index", i + 1) for i in range(call(pp, "Get number of points"))])
    trains = {}
    for m, f in pulse_files.items():
        if not f.exists():
            raise SystemExit(f"{m}: the build wrote no pulse times; --matched-span needs a voice_report "
                             "that takes a second path (validation/pulse_output.patch for older builds)")
        trains[m] = ms.read_pulses(f)
        f.unlink()
    return ms.unit(g, pts, trains)


def evaluate(item, methods, work, matched=False):
    group, name, sp_path, egg_path, reader = item
    x, sr = reader(sp_path)
    egg, sr2 = reader(egg_path)
    if sr != sr2 or len(x) != len(egg) or len(x) < sr // 2:
        return None
    try:
        times, f0 = ec.egg_f0(egg, sr, 0.0)
        g, _ = ec.closures(egg, sr, times, f0)
    except Exception:
        return None
    if len(g) < 30:
        return None
    agree = ec.f0_agreement(g, times, f0)
    if len(agree) == 0:
        return None
    out = work / f"{group}_{name}.wav"
    ec.write_mono(out, x / max(1e-9, np.abs(x).max()) * 0.9, sr)
    snd = parselmouth.Sound(str(out))
    pp = call([snd, snd.to_pitch_cc(pitch_floor=75, pitch_ceiling=600)], "To PointProcess (cc)")
    row = {"group": group, "file": name, "agree": float(np.mean(agree < 0.05)),
           "ref": ec.jitter_from_times(g),
           "Praat": (call(pp, "Get jitter (local)", 0, 0, 1e-4, 0.02, 1.3),
                     call([snd, pp], "Get shimmer (local)", 0, 0, 1e-4, 0.02, 1.3, 1.6))}
    pulse_files = {m: work / f"{group}_{name}.{m}.pulses.csv" for m in methods} if matched else {}
    for m, b in methods.items():
        row[m] = openphon_report(b, out, pulse_files.get(m))
    if matched:
        row["matched"] = matched_unit(g, pp, pulse_files)
    return row


def summary(rows, names, title):
    sel = [r for r in rows if r["ref"]
           and all(np.isfinite(r[n][0]) and np.isfinite(r[n][1]) for n in names)]
    if len(sel) < 5:
        print(f"{title}: {len(sel)} files, too few")
        return
    print(f"{title}: {len(sel)} files, reference jitter median {st.median(r['ref'] for r in sel):.5f}")
    for n in names:
        e = [(r[n][0] - r["ref"]) / r["ref"] for r in sel]
        rho = np.corrcoef(ec.rank(np.array([r[n][0] for r in sel])),
                          ec.rank(np.array([r["ref"] for r in sel])))[0, 1]
        line = (f"  {n}: jitter error {st.median(e):+.1%} (median |error| "
                f"{st.median(abs(v) for v in e):.1%}), rank correlation {rho:.3f}")
        if n != "Praat":
            s = [(r[n][1] - r["Praat"][1]) / r["Praat"][1] for r in sel if r["Praat"][1] > 0]
            line += f"; shimmer against Praat {st.median(s):+.1%} (median |.| {st.median(abs(v) for v in s):.1%})"
        print(line)


def summary_matched(rows, names, title):
    """The jitter lines of summary() on the matched span, for the rows that
    have a value from every source."""
    sel = [r for r in rows if r["ref"]
           and all(np.isfinite(r[n][0]) and np.isfinite(r[n][1]) for n in names)
           and r["matched"]["ref"] and all(r["matched"][n] is not None for n in names)]
    if len(sel) < 5:
        print(f"{title}, matched span: {len(sel)} files, too few")
        return
    kept = lambda n: (sum(r["matched"]["kept"][n][0] for r in sel),  # noqa: E731
                      sum(r["matched"]["kept"][n][1] for r in sel))
    shares = ", ".join(f"{n} {100 * kept(n)[0] / max(1, kept(n)[1]):.1f}%" for n in ["ref"] + names)
    check = max(abs(r["matched"]["praat_full"] - r["Praat"][0]) for r in sel)
    print(f"{title}, matched span: {len(sel)} files, reference jitter median "
          f"{st.median(r['matched']['ref'] for r in sel):.5f} (full span {st.median(r['ref'] for r in sel):.5f}); "
          f"periods kept {shares}; Praat rule against Get jitter, largest difference {check:.1e}")
    for n in names:
        e = [(r["matched"][n] - r["matched"]["ref"]) / r["matched"]["ref"] for r in sel]
        rho = np.corrcoef(ec.rank(np.array([r["matched"][n] for r in sel])),
                          ec.rank(np.array([r["matched"]["ref"] for r in sel])))[0, 1]
        print(f"  {n}: jitter error {st.median(e):+.1%} (median |error| "
              f"{st.median(abs(v) for v in e):.1%}), rank correlation {rho:.3f}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("corpus", choices=["ptdb", "svd_vowel", "svd_phrase", "keele"])
    ap.add_argument("cache", type=Path)
    ap.add_argument("--method", action="append", required=True)
    ap.add_argument("--threshold", action="append", type=float, default=[])
    ap.add_argument("--matched-span", action="store_true",
                    help="also score jitter on the span common to the reference and every method")
    args = ap.parse_args()
    methods = dict(m.split("=", 1) for m in args.method)
    names = ["Praat"] + list(methods)
    work = args.cache / f"work_{args.corpus}"
    work.mkdir(parents=True, exist_ok=True)
    items = list(prepare(args.corpus, args.cache))
    with ProcessPoolExecutor() as ex:
        rows = [r for r in ex.map(evaluate, items, [methods] * len(items), [work] * len(items),
                                  [args.matched_span] * len(items)) if r]
    print(f"{args.corpus}: {len(items)} pairs, {len(rows)} analysed; closure periods within 5 % "
          f"of the EGG F0 in a median {st.median(r['agree'] for r in rows):.1%} of periods per file")
    for thr in [0.9] + args.threshold:
        kept = [r for r in rows if r["agree"] >= thr]
        summary(kept, names, f"kept with at least {thr:.0%} agreement")
        if args.matched_span:
            summary_matched(kept, names, f"kept with at least {thr:.0%} agreement")
        if args.corpus.startswith("svd"):
            summary([r for r in kept if r["group"] == "healthy"], names, "  healthy")
            summary([r for r in kept if r["group"] != "healthy"], names, "  pathological")
            if args.matched_span:
                summary_matched([r for r in kept if r["group"] == "healthy"], names, "  healthy")
                summary_matched([r for r in kept if r["group"] != "healthy"], names, "  pathological")


if __name__ == "__main__":
    main()
