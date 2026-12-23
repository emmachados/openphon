"""Which octave openphon builds and Praat report, against glottal closures
found in the EGG or laryngograph signal without any pitch tracker.

Corpora (pitch_corpora.py): ptdb, keele, fda, svd (the groups that
egg_corpora.py reads) and heldout (the pairs of egg_octave_heldout.json).
All builds must have the same frame times. Praat and the published references
are sampled onto them by gridalign.sample_onto. Counts are given for every
frame and for those where a build differs from the first by over 1 % or is an
octave apart from Praat.

Usage: egg_octave.py CORPUS [CORPUS ...] CACHE --cli NAME=PATH
           [--cli NAME=PATH ...] [--out FILE] [--jobs N]
(the first --cli is the build the others are compared with)
"""
import argparse
import json
import sys
import tempfile
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import gridalign  # noqa: E402
import pitch_corpora as pc  # noqa: E402

CORPORA = ("ptdb", "keele", "fda", "svd", "heldout")
PTDB_SELECTION = HERE / "egg_octave_ptdb.json"
CLS = ("egg_unvoiced", "short_chain", "alternating", "irregular", "regular")
SCORES = ("same", "low", "high", "other", "unvoiced")
FOLLOW = ("short", "long", "other", "unvoiced")
LEVELS = {"q50": 0.5, "q25": 0.25}
MAX_INTERVAL = 0.02
ALT_MIN = 0.10
PERIOD_FACTOR = 1.3
ACTIVITY = 0.05


# Reference

def closures(egg, sr, q=0.5):
    """(instants s, dEGG heights): one closure per contact phase.

    A contact phase runs between crossings of lo + q (hi - lo), the extremes of
    the EGG within 25 ms; its closure is the steepest rise since the previous
    phase. A q of 0.25 admits the weak contacts of doubled cycles."""
    from scipy.ndimage import maximum_filter1d, minimum_filter1d
    from scipy.signal import butter, sosfiltfilt
    y = sosfiltfilt(butter(2, 40, "highpass", fs=sr, output="sos"), np.asarray(egg, float))
    d = np.gradient(y)
    if np.percentile(d, 99.9) < np.percentile(-d, 99.9):
        d, y = -d, -y
    size = 2 * int(round(0.025 * sr)) + 1
    hi, lo = maximum_filter1d(y, size=size), minimum_filter1d(y, size=size)
    rng = hi - lo
    above = y > lo + q * rng
    up = np.flatnonzero(above[1:] & ~above[:-1]) + 1
    dn = np.flatnonzero(~above[1:] & above[:-1]) + 1
    floor = ACTIVITY * np.percentile(rng, 99.9)
    out_t, out_h = [], []
    prev_dn = 0
    for u in up:
        k = np.searchsorted(dn, u)
        if k >= len(dn):
            break
        e = dn[k]
        mid = (u + e) // 2
        start = max(prev_dn, 1)
        prev_dn = e
        if rng[mid] < floor or e - start < 3:
            continue
        j = start + int(np.argmax(d[start:e]))
        if j <= 0 or j >= len(d) - 1:
            continue
        a, b, c = d[j - 1], d[j], d[j + 1]
        den = a - 2 * b + c
        out_t.append((j + (0.5 * (a - c) / den if den < 0 else 0.0)) / sr)
        out_h.append(b)
    return np.array(out_t), np.array(out_h)


def alternation(v):
    s = v.sum()
    return abs(np.sum(v * (1 - 2 * (np.arange(len(v)) % 2)))) / s if s > 0 else 0.0


def classify(c, h, t):
    """Per frame: class code (index into CLS), reference F0 (regular) and short
    and long readings (alternating).

    The window is the interval at t with up to three before and four after it.
    ALT_MIN is the modulation at which period doubling becomes audible (Bergan
    and Titze 2001)."""
    n = len(t)
    out = {"cls": np.zeros(n, int), "f_ref": np.full(n, np.nan), "f_s": np.full(n, np.nan),
           "f_l": np.full(n, np.nan)}
    if len(c) < 2:
        return out
    intervals = np.diff(c)
    valid = intervals <= MAX_INTERVAL
    for i, k in enumerate(np.searchsorted(c, t, side="right") - 1):
        if k < 0 or k >= len(intervals) or not valid[k]:
            continue
        j0 = k
        while j0 > k - 3 and j0 - 1 >= 0 and valid[j0 - 1]:
            j0 -= 1
        j1 = k
        while j1 < k + 4 and j1 + 1 < len(intervals) and valid[j1 + 1]:
            j1 += 1
        m = j1 - j0 + 1
        if m < 4:
            out["cls"][i] = 1
            continue
        w = intervals[j0:j1 + 1]
        e = m - m % 2
        if alternation(intervals[j0:j0 + e]) >= ALT_MIN or alternation(h[j0:j0 + e]) >= ALT_MIN:
            out["cls"][i] = 2
            out["f_s"][i] = 1.0 / np.median(w)
            out["f_l"][i] = 1.0 / np.median(w[:-1] + w[1:])
        elif w.max() / w.min() > PERIOD_FACTOR:
            out["cls"][i] = 3
        else:
            out["cls"][i] = 4
            out["f_ref"][i] = 1.0 / np.median(w)
    return out


def score(f, ref):
    """Index into SCORES of tool values f against reference F0 ref."""
    f = np.asarray(f, float)
    r = np.where(f > 0, f / ref, np.nan)
    code = np.full(len(f), 3)
    code[np.abs(r - 1) <= 0.2] = 0
    code[np.abs(r - 0.5) <= 0.1] = 1
    code[np.abs(r - 2) <= 0.4] = 2
    code[~(f > 0)] = 4
    return code


def follow(f, fs, fl):
    """Index into FOLLOW of tool values f against the short and long readings."""
    f = np.asarray(f, float)
    code = np.full(len(f), 2)
    code[np.abs(f / fs - 1) <= 0.2] = 0
    code[np.abs(f / fl - 1) <= 0.2] = 1
    code[~(f > 0)] = 3
    return code


def call(f, ref):
    """same / low / high / other for one value against one reference."""
    r = f / ref
    return "same" if abs(r - 1) <= 0.2 else "low" if abs(r - 0.5) <= 0.1 else "high" if abs(r - 2) <= 0.4 else "other"


# Items

def ptdb_triples(idx):
    """Utterances with microphone, laryngograph and reference files."""
    return sorted(u for u, k in pc.ptdb_entries(idx, ("MIC", "LAR", "REF")).items() if len(k) == 3)


def items(corpus, cache):
    """[{"id", "group", "speech" or "nsp", "egg", "reader", "pub"}]."""
    if corpus == "ptdb":
        ids = json.loads(PTDB_SELECTION.read_text())["ids"]
        if ids != ptdb_triples(pc.ptdb_index(cache)):
            raise ValueError("egg_octave_ptdb.json differs from the archive's sentences with microphone, "
                             "laryngograph and reference files")
        data = pc.fetch_ptdb(cache, ("MIC", "REF", "LAR"), ids)
        return [{"id": u, "group": d["sex"], "speech": d["MIC"], "egg": d["LAR"], "reader": "wav", "pub": d["REF"]}
                for u, d in data.items()]
    if corpus == "keele":
        return [{"id": u, "group": d["sex"], "speech": d["speech"], "egg": d["egg"], "reader": "wav", "pub": d["ref"]}
                for u, d in pc.fetch_keele(cache).items()]
    if corpus == "fda":
        return [{"id": d["id"], "group": d["sex"], "speech": d["wav"], "egg": d["lar"], "reader": "lar", "pub": d["fx"]}
                for d in pc.fetch_fda(cache)]
    if corpus == "svd":
        pairs, _ = pc.fetch_svd(cache)
        return [{"id": f"{tag}/{sp.stem}", "group": f"{kind}|{tag}", "nsp": sp, "egg": eg, "reader": "nsp", "pub": None}
                for (tag, _), kinds in sorted(pairs.items()) for kind, (sp, eg) in sorted(kinds.items())]
    return [{"id": f"{r['zip']}/{sp.stem}", "group": f"{r['kind']}|{r['zip']}", "nsp": sp, "egg": eg,
             "reader": "nsp", "pub": None}
            for r, sp, eg in pc.fetch_heldout(cache, pc.heldout_selection())]


def published(corpus, path, t):
    """Published F0 at the openphon frame times: 0 unvoiced, NaN uncovered or
    uncertain."""
    if path is None:
        return np.full(len(t), np.nan)
    if corpus == "fda":
        f, code = pc.fda_on_grid(pc.fda_sections(path), t)
        return np.where(code == "V", f, 0.0)
    tr, fr, code = (pc.ptdb_reference if corpus == "ptdb" else pc.keele_reference)(path)
    v = np.where(code == "V", fr, np.where(code == "U", 0.0, np.nan))
    s, present, _ = gridalign.sample_onto(tr, v, t)
    return np.where(present, s, np.nan)


def frames(job):
    corpus, it, binaries, tmp = job
    if it["reader"] == "nsp":
        from egg_corpora import read_nsp
        x, sr = read_nsp(it["nsp"])
        speech = Path(tmp) / f"{it['id'].replace('/', '__')}.wav"
        pc.write_wav(speech, np.clip(np.round(x * 32768), -32768, 32767), sr)
        egg, egg_sr = read_nsp(it["egg"])
    else:
        speech = it["speech"]
        egg, egg_sr = pc.read_fda_lar(it["egg"]) if it["reader"] == "lar" else pc.read_wav(it["egg"])
    tr = pc.tracks(binaries, speech)
    t = next(iter(tr.values()))[0]
    s, present, _ = gridalign.sample_onto(*tr.pop("Praat"), t)
    out = {"t": t, "Praat": np.where(present, s, np.nan), "published": published(corpus, it["pub"], t),
           **{name: f for name, (_, f) in tr.items()}}
    for tag, q in LEVELS.items():
        c, h = closures(egg, egg_sr, q)
        for k, v in classify(c, h, t).items():
            out[f"{k}_{tag}"] = v
    return out, pc.sha256(speech)


# Tables

def regular_table(z, m, tag, tools):
    reg = m & (z[f"cls_{tag}"] == 4)
    out = {}
    for name in tools:
        ok = reg & ~np.isnan(z[name])
        sc = score(z[name][ok], z[f"f_ref_{tag}"][ok])
        out[name] = {"frames": int(ok.sum()), **{SCORES[i]: int((sc == i).sum()) for i in range(5)}}
    return out


def alternating_table(z, m, tag, tools):
    alt = m & (z[f"cls_{tag}"] == 2)
    out = {}
    for name in tools:
        ok = alt & ~np.isnan(z[name])
        fo = follow(z[name][ok], z[f"f_s_{tag}"][ok], z[f"f_l_{tag}"][ok])
        out[name] = {"frames": int(ok.sum()), **{FOLLOW[i]: int((fo == i).sum()) for i in range(4)}}
    return out


def block(z, m, tag, tools):
    c = z[f"cls_{tag}"][m]
    return {"frames": int(m.sum()), "classes": {CLS[k]: int((c == k).sum()) for k in range(5)},
            "regular": regular_table(z, m, tag, tools), "alternating": alternating_table(z, m, tag, tools)}


def moved(a, b, rel=0.01):
    return (a > 0) & (b > 0) & (np.abs(a / np.where(b > 0, b, 1) - 1) > rel)


def octave_apart(a, p):
    r = a / np.where(p > 0, p, np.nan)
    return (a > 0) & (p > 0) & ((np.abs(r - 2) <= 0.4) | (np.abs(r - 0.5) <= 0.1))


def subsets(z, builds):
    first = builds[0]
    out = {f"{b} differs from {first} by more than 1 %": moved(z[b], z[first]) for b in builds[1:]}
    out.update({f"{b} and Praat an octave apart": octave_apart(z[b], z["Praat"]) for b in builds})
    return out


def groups(corpus, group):
    if corpus in ("svd", "heldout"):
        kinds = np.array([g.split("|")[0] for g in group])
        out = [(f"{k}, all groups", kinds == k) for k in ("vowel", "sentence")]
        for k in ("vowel", "sentence"):
            for g in sorted({g.split("|")[1] for g in group if g.startswith(k + "|")}):
                out.append((f"{k}, {g}", group == f"{k}|{g}"))
        return out
    return [("all", np.ones(len(group), bool))] + [(s, group == s) for s in ("female", "male")]


def file_rows(z, ids, tag, tools, builds):
    rows = []
    for fid in dict.fromkeys(ids):
        m = ids == fid
        reg = m & (z[f"cls_{tag}"] == 4)
        egg = float(np.median(z[f"f_ref_{tag}"][reg])) if reg.any() else None
        row = {"id": str(fid), "regular_frames": int(reg.sum()), "egg_median_f0": egg}
        base = z[builds[0]][m]
        for b in builds[1:]:
            vb, v = base[base > 0], z[b][m][z[b][m] > 0]
            row[f"{b}_moves_median"] = bool(len(vb) and len(v) and abs(np.median(v) / np.median(vb) - 1) > 0.05)
        for name in tools:
            v = z[name][reg]
            v = v[v > 0]
            med = float(np.median(v)) if len(v) else None
            row[name] = {"median_f0": med, "call": call(med, egg) if med is not None and egg is not None else "none"}
        rows.append(row)
    return rows


def file_counts(rows, tools):
    return {name: {k: sum(r[name]["call"] == k for r in rows) for k in ("same", "low", "high", "other", "none")}
            for name in tools}


def tables(corpus, z, builds):
    tools = list(builds) + ["Praat"] + (["published"] if np.isfinite(z["published"]).any() else [])
    subs = subsets(z, builds)
    out = {}
    for tag in LEVELS:
        per_group = {}
        for gname, gm in groups(corpus, z["group"]):
            if gm.any():
                per_group[gname] = {**block(z, gm, tag, tools),
                                    "subsets": {s: block(z, gm & sm, tag, tools) for s, sm in subs.items()}}
        rows = file_rows(z, z["id"], tag, tools, builds)
        files = {"all files with regular frames": file_counts([r for r in rows if r["regular_frames"]], tools)}
        for b in builds[1:]:
            sel = [r for r in rows if r[f"{b}_moves_median"]]
            files[f"files where {b} moves the median F0 by more than 5 % ({len(sel)})"] = file_counts(sel, tools)
        out[tag] = {"groups": per_group, "files": files, "per_file": rows}
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("corpus", nargs="+", choices=CORPORA)
    ap.add_argument("cache", type=Path)
    ap.add_argument("--cli", action="append", required=True, help="NAME=path of an openphon CLI build")
    ap.add_argument("--out", default="egg_octave.json")
    ap.add_argument("--jobs", type=int)
    args = ap.parse_args()
    binaries = pc.builds(args.cli)
    names = list(binaries)
    sources = pc.validation_sources("egg_octave.py", "egg_octave_ptdb.json", "egg_octave_heldout.json",
                                    "egg_corpora.py", "egg_check.py")
    before = {p: pc.sha256(p) for p in sources}
    report = {**pc.header(binaries, sources), "corpora": {}}
    for corpus in args.corpus:
        its = items(corpus, args.cache)
        with tempfile.TemporaryDirectory(prefix="openphon_egg_octave_") as tmp, ProcessPoolExecutor(args.jobs) as ex:
            res = list(ex.map(frames, [(corpus, it, binaries, tmp) for it in its], chunksize=4))
        z = {k: np.concatenate([r[k] for r, _ in res]) for k in res[0][0]}
        z["id"] = np.concatenate([[it["id"]] * len(r["t"]) for it, (r, _) in zip(its, res)])
        z["group"] = np.concatenate([[it["group"]] * len(r["t"]) for it, (r, _) in zip(its, res)])
        source = pc.CORPUS_INFO["svd" if corpus == "heldout" else corpus]
        report["corpora"][corpus] = {**source, "n_items": len(its), "n_frames": int(len(z["t"])),
                                     "audio_sha256": {it["id"]: h for it, (_, h) in zip(its, res)},
                                     **tables(corpus, z, names)}
    pc.check_sources(before)
    pc.write_report(args.out, report)
    for corpus, d in report["corpora"].items():
        for tag in LEVELS:
            for gname, g in d[tag]["groups"].items():
                if gname not in ("all", "vowel, all groups", "sentence, all groups"):
                    continue
                print(f"{corpus} {tag} {gname}: " + ", ".join(f"{k} {v:,}" for k, v in g["classes"].items()))
                for name, r in g["regular"].items():
                    print(f"  regular {name:10s} {r['frames']:8,}: " + ", ".join(f"{k} {r[k]:,}" for k in SCORES))
                for name, r in g["alternating"].items():
                    print(f"  alternating {name:10s} {r['frames']:8,}: " + ", ".join(f"{k} {r[k]:,}" for k in FOLLOW))
    print(f"Report: {args.out}")


if __name__ == "__main__":
    main()
