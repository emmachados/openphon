"""Formants of openphon builds and Praat against the hand-edited measurements
of Hillenbrand, Getty, Clark and Wheeler (1995), J. Acoust. Soc. Am. 97,
3099-3111: 1,668 /hVd/ words at 16 kHz.

The files come from the Wayback Machine captures listed in
hillenbrand_files.json and are never redistributed. Condition A has a ceiling
of 5500 Hz for every speaker; B has 5000 Hz for men, 5500 Hz for women and
8000 Hz for children. validation/README.md describes the scoring.

Usage: hillenbrand_formants.py select OUT DOWNLOADS   (apply the capture rule)
       hillenbrand_formants.py run CACHE --cli NAME=PATH [--cli NAME=PATH ...]
           [--out FILE] [--points CSV] [--jobs N]
"""
import argparse
import base64
import csv
import hashlib
import json
import math
import re
import subprocess
import sys
import urllib.parse
import zipfile
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import pitch_corpora as pc  # noqa: E402

MANIFEST = HERE / "hillenbrand_files.json"
USER_AGENT = "openphon-validation (hillenbrand_formants.py)"
ORIGIN = "homepages.wmich.edu/~hillenbr/"
FILES = ("voweldata/men.zip", "voweldata/women.zip", "voweldata/kids.zip",
         "voweldata/vowdata.dat", "voweldata/timedata.dat")
FIRST_TIMESTAMP = "20060101000000"
NOTICE = "not for public distribution"

TOKEN = re.compile(r"^([mwbg])(\d{2})([a-z]{2})\b")
GROUP_OF = {"m": "men", "w": "women", "b": "boys", "g": "girls"}
ZIP_OF = {"m": "men", "w": "women", "b": "kids", "g": "kids"}
GROUPS = ("men", "women", "boys", "girls")
VOWELS = ("iy", "ih", "ei", "eh", "ae", "ah", "aw", "oa", "oo", "uw", "uh", "er")
POINTS = ("ss", "p20", "p50", "p80")
COND = {"A": {"men": 5500, "women": 5500, "boys": 5500, "girls": 5500},
        "B": {"men": 5000, "women": 5500, "boys": 8000, "girls": 8000}}
TRACKS = ("unfiltered", "filtered")
MAX_OFF_US = 5000
TOL = 0.15
PATTERNS = ("extra_pole_below_F1", "extra_pole_between_F1_F2", "extra_pole_between_F2_F3",
            "F1_not_reported_toolF1_at_refF2", "F2_not_reported_toolF2_at_refF3",
            "F1F2_single_pole_between_toolF2_at_refF3")
CATEGORIES = ("ok", "value_in_higher_slot", "value_in_lower_slot", "gross_no_slot_within_tol",
              "missing_value_in_lower_slot", "missing_not_found", "ref_missing")


# Captures

def pick_capture(records, first=FIRST_TIMESTAMP):
    """The most recent status-200 CDX record from `first` on, or None."""
    ok = [r for r in records if r["statuscode"] == "200" and r["timestamp"] >= first]
    return max(ok, key=lambda r: r["timestamp"]) if ok else None


def cdx_digest(data):
    return base64.b32encode(hashlib.sha1(data).digest()).decode()


def has_notice(data, lines=10):
    """The notice in the first lines, which the 2003 files break across two."""
    head = " ".join(data.decode("latin-1").splitlines()[:lines])
    return NOTICE in " ".join(head.lower().split())


def select(out, downloads):
    """Apply the capture rule; fetch each file into DOWNLOADS/hillenbrand/."""
    root = Path(downloads) / "hillenbrand"
    root.mkdir(parents=True, exist_ok=True)
    files = []
    for path in FILES:
        q = urllib.parse.urlencode({"url": ORIGIN + path, "output": "json", "filter": "statuscode:200"})
        listing = root / f"cdx_{Path(path).name}.json"
        pc.download("https://web.archive.org/cdx/search/cdx?" + q, listing, user_agent=USER_AGENT)
        rows = json.loads(listing.read_text() or "[]")
        records = [dict(zip(rows[0], r)) for r in rows[1:]]
        cap = pick_capture(records)
        if cap is None:
            raise SystemExit(f"{path}: no status-200 capture from {FIRST_TIMESTAMP[:4]} on")
        url = f"https://web.archive.org/web/{cap['timestamp']}id_/{cap['original']}"
        dest = root / Path(path).name
        pc.download(url, dest, user_agent=USER_AGENT)
        data = dest.read_bytes()
        if cdx_digest(data) != cap["digest"]:
            raise SystemExit(f"{path}: payload differs from the CDX digest")
        if path.endswith(".dat") and has_notice(data):
            raise SystemExit(f"{path}: the capture carries the distribution notice")
        files.append({"path": path, "original_url": "https://" + ORIGIN + path, "wayback_url": url,
                      "timestamp": cap["timestamp"], "cdx_digest": cap["digest"], "bytes": len(data),
                      "sha256": hashlib.sha256(data).hexdigest(),
                      "captures_200": [[r["timestamp"], r["digest"]]
                                       for r in sorted(records, key=lambda r: r["timestamp"])]})
        print(path, cap["timestamp"], len(data), files[-1]["sha256"][:16], flush=True)
    doc = {"corpus": "Hillenbrand, Getty, Clark and Wheeler (1995) vowel recordings and measurements",
           "paper": "J. Acoust. Soc. Am. 97(5), 3099-3111",
           "site": "https://homepages.wmich.edu/~hillenbr/voweldata.html (no longer resolves)",
           "licence": LICENCE, "capture_rule": RULE, "files": files}
    Path(out).write_text(json.dumps(doc, indent=1) + "\n")


LICENCE = ("No licence or terms of use was found. The page and the readme state none; the vowdata.dat used opens with "
           "\"(c) 1995 James Hillenbrand\" and nothing more. The 2003 captures of bigdata.dat, vowdata.ds and "
           "misid.dat opened with \"(c) 1995 James Hillenbrand. This data file is not for public distribution and "
           "should not be "
           "used without written permission from the author.\"; every capture of those files from "
           "17 September 2006 on (of vowdata.ds from 17 November 2004 on) has the digest of a copy without the "
           "notice. Only captures from 2006 onwards are used. The files are fetched for scoring "
           "and never redistributed.")
RULE = ("Fixed on 1 November 2026 before the CDX index was queried. For each file: the Wayback CDX records of its URL "
        "with HTTP status 200 and a timestamp of 20060101000000 or later; the most recent of them, fetched raw (id_); "
        "its base32 SHA-1 must equal the CDX digest, and a text file whose first ten lines contain \"not for public "
        "distribution\" is not used. Runs fetch exactly the URLs below and check their SHA-256.")


def fetch(cache, manifest):
    """{token: wav path} and the paths of vowdata.dat and timedata.dat, from
    the pinned captures. The WAVs go to CACHE/hillenbrand/audio/<archive>/."""
    root = Path(cache) / "hillenbrand"
    root.mkdir(parents=True, exist_ok=True)
    paths = {}
    for f in manifest["files"]:
        dest = root / Path(f["path"]).name
        if not (dest.exists() and pc.sha256(dest) == f["sha256"]):
            part = dest.with_name(dest.name + ".part")
            pc.download(f["wayback_url"], part, user_agent=USER_AGENT)
            part.replace(dest)
        if pc.sha256(dest) != f["sha256"]:
            raise ValueError(f"{dest.name}: SHA-256 differs from hillenbrand_files.json")
        paths[Path(f["path"]).name] = dest
    wavs = {}
    for z in ("men", "women", "kids"):
        with zipfile.ZipFile(paths[f"{z}.zip"]) as zf:
            for name in zf.namelist():
                if not re.fullmatch(r"[mwbg]\d\d[a-z]{2}\.wav", name):
                    continue
                d = root / "audio" / z / name
                d.parent.mkdir(parents=True, exist_ok=True)
                d.write_bytes(zf.read(name))
                wavs[name[:-4]] = d
    return wavs, paths["vowdata.dat"], paths["timedata.dat"]


# Reference

def _rows(path):
    for line in Path(path).read_text(encoding="latin-1").splitlines():
        m = TOKEN.match(line.strip())
        if m:
            yield line.split()


def _hz(v):
    x = float(v)
    return 0.0 if x == 0 else x


def read_vowdata(path):
    """{token: {"ss", "p20", "p50", "p80": [F1, F2, F3]}}; 0 = not measurable."""
    out = {}
    for f in _rows(path):
        v = [float(x) for x in f[1:16]]
        out[f[0]] = {"ss": [_hz(x) for x in v[2:5]], "p20": [_hz(x) for x in v[6:9]],
                     "p50": [_hz(x) for x in v[9:12]], "p80": [_hz(x) for x in v[12:15]]}
    return out


def read_timedata(path):
    """{token: (start, end, center1, center2)} in ms."""
    return {f[0]: tuple(float(x) for x in f[1:5]) for f in _rows(path)}


def point_times(t):
    """Reference times in s: steady state at Center1, the first judge's time,
    and the others at Start + p (End - Start)."""
    start, end, c1, _ = t
    dur = end - start
    return {"ss": c1 / 1000.0, "p20": (start + 0.2 * dur) / 1000.0, "p50": (start + 0.5 * dur) / 1000.0,
            "p80": (start + 0.8 * dur) / 1000.0}


def token_meta(name):
    m = TOKEN.match(name)
    return {"group": GROUP_OF[m.group(1)], "speaker": m.group(1) + m.group(2), "vowel": m.group(3)}


# Tracks

def track_options(usage):
    """Options that give each track, from a build's usage text."""
    if "--bandwidth-filter" in usage:
        return {"unfiltered": [], "filtered": ["--bandwidth-filter"]}
    if "--raw" in usage:
        return {"unfiltered": ["--raw"], "filtered": []}
    raise ValueError("The usage text names neither --bandwidth-filter nor --raw")


def cli_usage(binary):
    out = subprocess.run([str(binary), "--help"], capture_output=True, text=True, env=pc.ENV)
    return out.stdout + out.stderr


def cli_formants(binary, wav, ceiling, options):
    cmd = [str(binary), "formants", str(wav), "--ceiling", str(ceiling), *options]
    out = subprocess.run(cmd, check=True, capture_output=True, text=True, env=pc.ENV).stdout
    a = np.array([line.split(",") for line in out.strip().splitlines()[1:]], dtype=float)
    return a[:, 0], a[:, 1:6]


def praat_formants(wav, ceiling):
    import parselmouth
    fm = parselmouth.Sound(str(wav)).to_formant_burg(time_step=0.01, max_number_of_formants=5,
                                                     maximum_formant=ceiling, window_length=0.025,
                                                     pre_emphasis_from=50)
    t, f = [], []
    for x in fm.xs():
        t.append(float(f"{x:.6f}"))
        row = []
        for i in range(1, 6):
            v = fm.get_value_at_time(i, x)
            row.append(0.0 if (v is None or math.isnan(v)) else float(f"{v:.3f}"))
        f.append(row)
    return np.array(t), np.array(f)


def nearest(times, t):
    """(index or None, offset in us, tie): nearest frame, the earlier on ties."""
    off = np.rint((np.asarray(times) - t) * 1e6).astype(np.int64)
    a = np.abs(off)
    m = a.min()
    idx = int(np.flatnonzero(a == m)[0])
    tie = int(np.sum(a == m) > 1)
    return (None if m > MAX_OFF_US else idx), int(off[idx]), tie


def token_rows(job):
    """Sampled points of one token for every condition and tool."""
    name, wav, ref, times, binaries, options = job
    meta = token_meta(name)
    pts = point_times(times)
    tracks = {}
    for c in sorted({COND[k][meta["group"]] for k in COND}):
        for b, path in binaries.items():
            for kind in TRACKS:
                tracks[(f"{b}_{kind}", c)] = cli_formants(path, wav, c, options[b][kind])
        tracks[("Praat", c)] = praat_formants(wav, c)
    rows = []
    for cond, cmap in COND.items():
        c = cmap[meta["group"]]
        for (tool, cc), (t, F) in tracks.items():
            if cc != c:
                continue
            for p in POINTS:
                idx, off, tie = nearest(t, pts[p])
                vals = [0.0] * 5 if idx is None else [float(f"{v:.3f}") for v in F[idx]]
                rows.append({"token": name, **meta, "condition": cond, "ceiling_hz": c, "tool": tool,
                             "point": p, "t_s": pts[p], "ref": ref[p], "frame_found": int(idx is not None),
                             "offset_us": off, "tie": tie, "f": vals})
    return rows, pc.sha256(wav)


# Scoring

def stats(err, pct):
    err, pct = np.asarray(err, float), np.asarray(pct, float)
    keys = ("median_abs_hz", "signed_median_hz", "rmse_hz", "p95_abs_hz", "max_abs_hz",
            "median_abs_pct", "signed_median_pct", "rms_pct", "p95_abs_pct", "max_abs_pct")
    if not len(err):
        return dict.fromkeys(keys)
    ae, ap = np.abs(err), np.abs(pct)
    return dict(zip(keys, map(float, (np.median(ae), np.median(err), np.sqrt(np.mean(err ** 2)),
                                     np.percentile(ae, 95), ae.max(), np.median(ap), np.median(pct),
                                     np.sqrt(np.mean(pct ** 2)), np.percentile(ap, 95), ap.max()))))


def slot_stats(ref, val, found):
    rp, tp = ref > 0, val > 0
    paired = rp & tp
    err = val[paired] - ref[paired]
    return {"n_slots": int(len(ref)), "n_ref_missing": int((~rp).sum()), "n_ref_present": int(rp.sum()),
            "n_tool_missing": int((rp & ~tp).sum()), "n_tool_no_frame": int((rp & (found == 0)).sum()),
            "n_paired": int(paired.sum()), **stats(err, 100.0 * err / ref[paired])}


def within(v, r):
    return (v > 0) & (r > 0) & (np.abs(v - r) <= TOL * r)


def matches(v, k, R):
    """v lies within TOL of reference Fk and no other reference formant is closer."""
    m = within(v, R[k])
    for j, rj in R.items():
        if j != k:
            m &= ~((rj > 0) & (np.abs(v - rj) < np.abs(v - R[k])))
    return m


def slot_categories(F, R, k):
    r, v = R[k], F[k]
    n = len(r)
    ok = within(v, r)
    hi, lo = np.zeros(n, bool), np.zeros(n, bool)
    dist_hi, dist_lo = np.full(n, np.inf), np.full(n, np.inf)
    for j in range(1, 6):
        mj = matches(F[j], k, R)
        dj = np.where(mj, np.abs(F[j] - r), np.inf)
        if j > k:
            hi |= mj
            dist_hi = np.minimum(dist_hi, dj)
        elif j < k:
            lo |= mj
            dist_lo = np.minimum(dist_lo, dj)
    present, refp = v > 0, r > 0
    cat = np.full(n, "", dtype=object)
    cat[refp & present & ok] = "ok"
    wrong = refp & present & ~ok
    cat[wrong & hi & (dist_hi <= dist_lo)] = "value_in_higher_slot"
    cat[wrong & lo & (dist_lo < dist_hi)] = "value_in_lower_slot"
    cat[wrong & ~hi & ~lo] = "gross_no_slot_within_tol"
    miss = refp & ~present
    cat[miss & lo] = "missing_value_in_lower_slot"
    cat[miss & ~lo] = "missing_not_found"
    cat[~refp] = "ref_missing"
    return cat


def patterns(F, R):
    f1, f2, f3, f4 = F[1], F[2], F[3], F[4]
    r1, r2, r3 = R[1], R[2], R[3]
    return {
        "extra_pole_below_F1": matches(f2, 1, R) & (f1 > 0) & (f1 < r1 * (1 - TOL)),
        "extra_pole_between_F1_F2": within(f1, r1) & (f2 > r1 * (1 + TOL)) & (f2 < r2 * (1 - TOL)) & matches(f3, 2, R),
        "extra_pole_between_F2_F3": (within(f1, r1) & within(f2, r2) & (f3 > r2 * (1 + TOL)) & (f3 < r3 * (1 - TOL))
                                     & matches(f4, 3, R)),
        "F1_not_reported_toolF1_at_refF2": matches(f1, 2, R) & ~within(f1, r1),
        "F2_not_reported_toolF2_at_refF3": within(f1, r1) & matches(f2, 3, R) & ~within(f2, r2),
        "F1F2_single_pole_between_toolF2_at_refF3": ((f1 > r1 * (1 + TOL)) & (f1 < r2 * (1 - TOL)) & matches(f2, 3, R)
                                                     & ~within(f2, r2)),
    }


def arrays(rows):
    return {"token": np.array([r["token"] for r in rows]), "group": np.array([r["group"] for r in rows]),
            "vowel": np.array([r["vowel"] for r in rows]), "point": np.array([r["point"] for r in rows]),
            "found": np.array([r["frame_found"] for r in rows]), "off": np.array([r["offset_us"] for r in rows]),
            "tie": np.array([r["tie"] for r in rows]),
            "F": {i: np.array([r["f"][i - 1] for r in rows], float) for i in range(1, 6)},
            "R": {i: np.array([r["ref"][i - 1] for r in rows], float) for i in range(1, 4)}}


def score(rows):
    """All tables for the rows of one condition and tool."""
    a = arrays(rows)
    groups = {g: a["group"] == g for g in GROUPS}
    groups["all"] = np.ones(len(rows), bool)
    pts = {p: a["point"] == p for p in POINTS}
    pts["all4"] = np.ones(len(rows), bool)
    errors = {g: {p: {k: slot_stats(a["R"][k][gm & pm], a["F"][k][gm & pm], a["found"][gm & pm]) for k in (1, 2, 3)}
                  for p, pm in pts.items()} for g, gm in groups.items()}
    by_vowel = {g: {v: {k: slot_stats(a["R"][k][gm & vm], a["F"][k][gm & vm], a["found"][gm & vm]) for k in (1, 2, 3)}
                    for v, vm in ((v, a["vowel"] == v) for v in VOWELS)} for g, gm in groups.items()}
    cats = {k: slot_categories(a["F"], a["R"], k) for k in (1, 2, 3)}
    pats = patterns(a["F"], a["R"])
    nothing = np.all(np.stack([a["F"][i] <= 0 for i in range(1, 6)]), axis=0) | (a["found"] == 0)
    labelling, missing = {}, {}
    for g, gm in groups.items():
        labelling[g] = {"n_points": int(gm.sum()), "patterns": {p: int((m & gm).sum()) for p, m in pats.items()},
                        "slots": {k: {c: int(((cats[k] == c) & gm).sum()) for c in CATEGORIES} for k in (1, 2, 3)}}
        toks = {}
        for t, n in zip(a["token"][gm], nothing[gm]):
            toks[t] = toks.get(t, True) and bool(n)
        missing[g] = {"n_points": int(gm.sum()), "n_points_no_formant": int((nothing & gm).sum()),
                      "n_points_no_frame": int(((a["found"] == 0) & gm).sum()), "n_tokens": len(toks),
                      "n_tokens_nothing_at_all_4_points": sum(toks.values())}
    o = np.abs(a["off"]) / 1000.0
    offsets = {"n": int(len(o)), "median_abs_offset_ms": float(np.median(o)), "max_abs_offset_ms": float(o.max()),
               "n_ties_earlier_frame_taken": int(a["tie"].sum())}
    return {"errors": errors, "by_vowel": by_vowel, "labelling": labelling, "nothing_returned": missing,
            "offsets": offsets}


def check_filter(rows, builds):
    """Equal tracks would mean that the filter was not applied."""
    for b in builds:
        values = [[r["f"] for r in rows if r["tool"] == f"{b}_{kind}"] for kind in TRACKS]
        if values[0] == values[1]:
            raise ValueError(f"{b}: the filtered and unfiltered tracks are equal")


def write_points(path, rows):
    with open(path, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["token", "group", "vowel", "condition", "ceiling_hz", "point", "t_s", "ref_f1", "ref_f2", "ref_f3",
                    "tool", "frame_found", "offset_ms", "tie", "f1", "f2", "f3", "f4", "f5"])
        for r in rows:
            w.writerow([r["token"], r["group"], r["vowel"], r["condition"], r["ceiling_hz"], r["point"],
                        f"{r['t_s']:.6f}", *r["ref"], r["tool"], r["frame_found"], f"{r['offset_us'] / 1000:.3f}",
                        r["tie"], *(f"{v:.3f}" for v in r["f"])])


def run(args):
    binaries = pc.builds(args.cli)
    options = {b: track_options(cli_usage(path)) for b, path in binaries.items()}
    sources = pc.validation_sources("hillenbrand_formants.py", "hillenbrand_files.json")
    before = {p: pc.sha256(p) for p in sources}
    manifest = json.loads(MANIFEST.read_text())
    wavs, vow, tim = fetch(args.cache, manifest)
    vd, td = read_vowdata(vow), read_timedata(tim)
    names = sorted(vd)
    if len(names) != 1668 or set(names) - set(wavs) or set(names) - set(td):
        raise ValueError("vowdata.dat, timedata.dat and the recordings do not cover the same 1,668 tokens")
    with ProcessPoolExecutor(args.jobs) as ex:
        res = list(ex.map(token_rows, [(n, wavs[n], vd[n], td[n], binaries, options) for n in names], chunksize=4))
    rows = [r for rs, _ in res for r in rs]
    check_filter(rows, binaries)
    tools = [f"{b}_{kind}" for b in binaries for kind in TRACKS] + ["Praat"]
    report = {**pc.header(binaries, sources), "corpus": manifest["corpus"], "licence": manifest["licence"],
              "files": [{k: f[k] for k in ("path", "wayback_url", "timestamp", "sha256")} for f in manifest["files"]],
              "conditions": COND, "track_options": options, "n_tokens": len(names),
              "audio_sha256": {n: h for n, (_, h) in zip(names, res)}, "scores": {}}
    for cond in COND:
        report["scores"][cond] = {t: score([r for r in rows if r["condition"] == cond and r["tool"] == t])
                                  for t in tools}
    pc.check_sources(before)
    pc.write_report(args.out, report)
    if args.points:
        write_points(args.points, rows)
    for cond in COND:
        s = report["scores"][cond]
        print(f"Condition {cond} ({', '.join(f'{g} {c}' for g, c in COND[cond].items())} Hz)")
        for t in tools:
            e, lab = s[t]["errors"]["all"]["all4"], s[t]["labelling"]["all"]["patterns"]
            print(f"  {t:18s} empty F2 {e[2]['n_tool_missing']:,} of {e[2]['n_ref_present']:,}, "
                  f"F3 {e[3]['n_tool_missing']:,} of {e[3]['n_ref_present']:,}; "
                  f"F2 not reported {lab['F2_not_reported_toolF2_at_refF3']:,}; "
                  f"extra F1-F2 pole {lab['extra_pole_between_F1_F2']:,}; "
                  f"p95 F1/F2/F3 {e[1]['p95_abs_hz']:.1f} / {e[2]['p95_abs_hz']:.1f} / {e[3]['p95_abs_hz']:.1f} Hz")
    print(f"Report: {args.out}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("select")
    s.add_argument("out", type=Path)
    s.add_argument("downloads", type=Path)
    r = sub.add_parser("run")
    r.add_argument("cache", type=Path)
    r.add_argument("--cli", action="append", required=True, help="NAME=path of an openphon CLI build")
    r.add_argument("--out", default="hillenbrand_formants.json")
    r.add_argument("--points", type=Path, help="also write every sampled point to this CSV")
    r.add_argument("--jobs", type=int)
    args = ap.parse_args()
    if args.cmd == "select":
        select(args.out, args.downloads)
    else:
        run(args)


if __name__ == "__main__":
    main()
