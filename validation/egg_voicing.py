"""Voicing decisions of openphon builds and Praat against a voicing
reference derived from EGG or laryngograph closures.

Corpora (pitch_corpora.py): ptdb (30 sentences of each speaker), keele
(passages), keele_sent (their sentences of at least 1 s), svd_vowel,
svd_phrase and avid (the stretches of egg_check.py). Closures are sought where
Praat finds a pitch in the EGG, which sets the reference's voiced extent.
Tracks are sampled onto gridalign's 10 ms grid; the error is misses plus false
alarms over scored frames. ptdb and keele are also scored against the
published references, at the documented and at the measured times.

Usage: egg_voicing.py CORPUS [CORPUS ...] CACHE --cli NAME=PATH
           [--cli NAME=PATH ...] [--out FILE] [--jobs N]
"""
import argparse
import sys
import tempfile
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import gridalign  # noqa: E402
import pitch_corpora as pc  # noqa: E402

CORPORA = ("ptdb", "keele", "keele_sent", "svd_vowel", "svd_phrase", "avid")
KEELE_MIN_SENTENCE = 20000  # samples, 1 s at 20 kHz
MIN_CLOSURES = 30


# Reference

def closures_of(egg, sr, t0=0.0):
    from egg_check import closures, egg_f0
    times, f0 = egg_f0(egg, sr, t0)
    g, _ = closures(egg, sr, times, f0)
    return g, np.asarray(times), np.asarray(f0)


def period_table(g, times, f0):
    p = np.diff(g)
    fm = np.interp(g[:-1] + p / 2, times, f0, left=0, right=0)
    short = p <= 0.02
    checkable = short & (fm > 0)
    agree = checkable & (np.abs(1 / np.where(p > 0, p, 1) - fm) / np.where(fm > 0, fm, 1) < 0.05)
    return p, short, checkable, agree


def agreement(g, times, f0, a=None, b=None):
    """Share of checkable periods (those starting in [a, b) if given) that
    agree, and their number."""
    if len(g) < 2:
        return 0.0, 0
    _, _, checkable, agree = period_table(g, times, f0)
    sel = np.ones(len(checkable), bool) if a is None else (g[:-1] >= a) & (g[:-1] < b)
    n = int((checkable & sel).sum())
    return (float((agree & sel).sum()) / n if n else 0.0), n


def kept(g, times, f0, threshold):
    share, n = agreement(g, times, f0)
    return len(g) >= MIN_CLOSURES and n > 0 and share >= threshold


def label_at(g, times, f0, t):
    """V, U or X at times t: V in a period of at most 20 ms whose rate is
    within 5 % of the EGG's F0, X in another such period, U elsewhere."""
    t = np.asarray(t, dtype=float)
    code = np.full(len(t), "U", dtype="<U1")
    if len(g) < 2:
        return code
    _, short, _, agree = period_table(g, times, f0)
    i = np.searchsorted(g, t, side="right") - 1
    inside = (i >= 0) & (i < len(short))
    ii = np.clip(i, 0, len(short) - 1)
    code[inside & short[ii] & agree[ii]] = "V"
    code[inside & short[ii] & ~agree[ii]] = "X"
    return code


def transition_distance(voiced):
    """Frames to the nearest change of the voiced label; 0 for the two frames
    either side of a change."""
    n = len(voiced)
    ch = np.flatnonzero(voiced[1:] != voiced[:-1])
    if not len(ch):
        return np.full(n, 10 ** 6)
    edges = np.sort(np.concatenate([ch, ch + 1]))
    i = np.arange(n)
    j = np.clip(np.searchsorted(edges, i), 1, len(edges) - 1)
    return np.minimum(np.abs(i - edges[j - 1]), np.abs(i - edges[j]))


# Scoring

def score_against(code, grid, tr):
    """Counts of each track against reference codes at grid times, on frames
    labelled V or U and covered by every track."""
    samp = {k: gridalign.sample_onto(t, f, grid) for k, (t, f) in tr.items()}
    return score_values(code, {k: np.where(s[1], s[0], np.nan) for k, s in samp.items()})


def score_values(code, values):
    """The same from each track's F0 at the code's frames, NaN if uncovered."""
    cov = np.logical_and.reduce([np.isfinite(f) for f in values.values()])
    keep = cov & (code != "X")
    rv = code[keep] == "V"
    out = {"n": int(keep.sum()), "n_v": int(rv.sum()), "n_u": int((~rv).sum()), "n_x": int((cov & (code == "X")).sum())}
    for k, f in values.items():
        tv = f[keep] > 0
        out[f"{k}_miss"], out[f"{k}_fa"] = int((rv & ~tv).sum()), int((~rv & tv).sum())
    return out


def egg_scores(row, n, sr, g, times, f0, tr, t_off=0.0):
    first = next(iter(tr.values()))[0]
    origin = gridalign.balanced_origin([first[0], tr["Praat"][0][0]], pc.STEP)
    grid = gridalign.canonical_grid(n / sr, pc.STEP, origin)
    code = label_at(g, times, f0, grid + t_off)
    row.update({f"egg|{k}": v for k, v in score_against(code, grid, tr).items()})


def keep_flags(row, g, times, f0):
    share, n = agreement(g, times, f0)
    row.update({"closures": int(len(g)), "agree": round(share, 4), "checkable": n,
                "keep90": int(kept(g, times, f0, 0.9)), "keep80": int(kept(g, times, f0, 0.8))})


def published_scores(row, corpus, grid, pcode, g, times, f0, tr, binaries, wav):
    """Tracks and the rule against the published reference, at its documented
    frame times and at the measured ones."""
    lag, position = pc.reference_positions(corpus)[row["group"]]
    rule_scores(row, "rule_vs_pub", label_at(g, times, f0, grid), pcode)
    rule_scores(row, "rule_vs_pub_measured", label_at(g, times, f0, grid + lag), pcode)
    row.update({f"pub|{k}": v for k, v in score_against(pcode, grid, tr).items()})
    values = pc.tracks_at(binaries, wav, grid + position)
    row.update({f"pub_measured|{k}": v for k, v in score_values(pcode, values).items()})


def rule_scores(row, name, dcode, pcode):
    both = (dcode != "X") & (pcode != "X")
    near = transition_distance(pcode == "V") <= 1
    a = both & (dcode == "V") & (pcode == "U")
    b = both & (dcode == "U") & (pcode == "V")
    counts = {"n": both, "pubV": both & (pcode == "V"), "pubU": both & (pcode == "U"),
              "ruleV_pubU": a, "ruleV_pubU_edge": a & near, "ruleU_pubV": b, "ruleU_pubV_edge": b & near,
              "ruleX": (dcode == "X") & (pcode != "X")}
    row.update({f"{name}|{k}": int(v.sum()) for k, v in counts.items()})


# Units

def do_ptdb(job):
    uid, d, binaries, _ = job
    x, sr = pc.read_wav(d["MIC"])
    e, sr2 = pc.read_wav(d["LAR"])
    row = {"group": d["speaker"], "unit": uid, "sex": d["sex"], "audio_sha256": pc.sha256(d["MIC"])}
    if sr != sr2 or len(x) != len(e):
        return {**row, "skip": "length or rate differs"}
    g, times, f0 = closures_of(e, sr)
    keep_flags(row, g, times, f0)
    tr = pc.tracks(binaries, d["MIC"])
    egg_scores(row, len(x), sr, g, times, f0, tr)
    grid, _, pcode = pc.ptdb_reference(d["REF"])
    published_scores(row, "ptdb", grid, pcode, g, times, f0, tr, binaries, d["MIC"])
    return row


def do_keele(job):
    uid, d, binaries, _ = job
    x, sr = pc.read_wav(d["speech"])
    e, _ = pc.read_wav(d["egg"])
    row = {"group": uid[:2], "unit": uid, "sex": d["sex"], "audio_sha256": pc.sha256(d["speech"])}
    g, times, f0 = closures_of(e, sr)
    keep_flags(row, g, times, f0)
    tr = pc.tracks(binaries, d["speech"])
    egg_scores(row, len(x), sr, g, times, f0, tr)
    grid, _, pcode = pc.keele_reference(d["ref"])
    published_scores(row, "keele", grid, pcode, g, times, f0, tr, binaries, d["speech"])
    return row


def do_keele_sent(job):
    (uid, k, a, b), d, binaries, tmp = job
    x, sr = pc.read_wav(d["speech"])
    e, _ = pc.read_wav(d["egg"])
    cut = Path(tmp) / f"{uid}_{k}.wav"
    pc.write_wav(cut, np.round(x[a:b] * 32768), sr)
    row = {"group": uid[:2], "unit": f"{uid}_{k}", "sex": d["sex"], "audio_sha256": pc.sha256(cut)}
    g, times, f0 = closures_of(e[a:b], sr)
    keep_flags(row, g, times, f0)
    tr = pc.tracks(binaries, cut)
    egg_scores(row, b - a, sr, g, times, f0, tr)
    grid, _, pcode = pc.keele_reference(d["ref"])
    inside = (grid >= a / sr + 0.02) & (grid < b / sr - 0.02)
    published_scores(row, "keele", grid[inside] - a / sr, pcode[inside], g, times, f0, tr, binaries, cut)
    return row


def do_svd(job):
    (tag, session, kind), (sp, eg, sex), binaries, tmp = job
    from egg_corpora import read_nsp
    x, sr = read_nsp(sp)
    e, sr2 = read_nsp(eg)
    row = {"group": tag, "unit": sp.stem, "sex": sex}
    if sr != sr2 or len(x) != len(e) or len(x) < sr // 2:
        return {**row, "skip": "length or rate differs, or shorter than 0.5 s"}
    wav = Path(tmp) / f"{tag}__{sp.stem}.wav"
    pc.write_wav(wav, np.round(x * 32768), sr)
    row["audio_sha256"] = pc.sha256(wav)
    try:
        g, times, f0 = closures_of(e, sr)
    except Exception as exc:  # egg_corpora.evaluate leaves such files out too
        return {**row, "skip": f"closures failed: {type(exc).__name__}"}
    keep_flags(row, g, times, f0)
    egg_scores(row, len(x), sr, g, times, f0, pc.tracks(binaries, wav))
    return row


def do_avid(job):
    """egg_check.recording's stretches, each with its voicing scores."""
    path, sex, binaries, tmp = job
    import egg_check as ec
    x, sr = ec.read_stereo(path)
    speech, egg = x[1 - ec.EGG_CHANNEL], x[ec.EGG_CHANNEL]
    start = 5 * sr
    times, f0 = ec.egg_f0(egg[start:], sr, start / sr)
    g, _ = ec.closures(egg, sr, times, f0)
    g = g[g >= start / sr]
    times, f0 = np.asarray(times), np.asarray(f0)
    agree = ec.f0_agreement(g, times, f0)
    if np.mean(agree < 0.05) < ec.MIN_SPEAKER_AGREEMENT:
        return [{"group": path.stem, "unit": path.stem, "sex": sex,
                 "skip": f"recording left out by egg_check's 50 % rule ({np.mean(agree < 0.05):.3f})"}]
    v = np.interp(np.arange(len(egg)) / sr, times, (f0 > 0).astype(float), left=0, right=0) > 0.5
    idx = np.flatnonzero(v[start:]) + start
    spans, a = [], idx[0] if len(idx) else None
    for i0, i1 in zip(idx[:-1], idx[1:]):
        if i1 - i0 > 0.3 * sr:
            spans.append((a, i0))
            a = i1
    if a is not None:
        spans.append((a, idx[-1]))
    spans = [(max(0, a - int(0.1 * sr)), min(len(egg), b + int(0.1 * sr)))
             for a, b in spans if sr <= b - a <= 8 * sr]
    step = max(1, len(spans) // ec.STRETCHES_PER_SPEAKER)
    rows = []
    for k, (a, b) in enumerate(spans[::step][:ec.STRETCHES_PER_SPEAKER]):
        out = Path(tmp) / f"{path.stem}_{k}.wav"
        ec.write_mono(out, speech[a:b], sr)
        tg = g[(g >= a / sr) & (g < b / sr)]
        ac = ec.f0_agreement(tg, times, f0)
        row = {"group": path.stem, "unit": out.stem, "sex": sex, "audio_sha256": pc.sha256(out),
               "closures": int(len(tg)), "agree": round(float(np.mean(ac < 0.05)) if len(ac) else 0.0, 4),
               "checkable": int(len(ac))}
        row["keep90"] = int(len(tg) >= MIN_CLOSURES and row["agree"] >= 0.9)
        row["keep80"] = int(len(tg) >= MIN_CLOSURES and row["agree"] >= 0.8)
        egg_scores(row, b - a, sr, g, times, f0, pc.tracks(binaries, out), t_off=a / sr)
        out.unlink()
        rows.append(row)
    return rows


def jobs(corpus, cache, binaries, tmp):
    if corpus == "ptdb":
        ids = pc.ptdb_first30(pc.ptdb_index(cache))
        data = pc.fetch_ptdb(cache, ("MIC", "REF", "LAR"), ids)
        return do_ptdb, [(u, d, binaries, tmp) for u, d in data.items()]
    if corpus in ("keele", "keele_sent"):
        data = pc.fetch_keele(cache)
        if corpus == "keele":
            return do_keele, [(u, d, binaries, tmp) for u, d in data.items()]
        return do_keele_sent, [((u, k, a, b), d, binaries, tmp) for u, d in data.items()
                               for k, a, b in pc.keele_sentences(d["meta"], KEELE_MIN_SENTENCE)]
    if corpus.startswith("svd"):
        kind = "vowel" if corpus == "svd_vowel" else "sentence"
        pairs, sex = pc.fetch_svd(cache)
        return do_svd, [((tag, s, kind), (*kinds[kind], sex.get((tag, s), "?")), binaries, tmp)
                        for (tag, s), kinds in sorted(pairs.items()) if kind in kinds]
    return do_avid, [(p, s.lower(), binaries, tmp) for p, s in pc.fetch_avid(cache)]


# Tables

def total(rows, k):
    return sum(r.get(k, 0) or 0 for r in rows)


def subsets(rows, corpus):
    out = [("female", [r for r in rows if r["sex"] == "female"]), ("male", [r for r in rows if r["sex"] == "male"]),
           ("all", rows)]
    if corpus.startswith("svd"):
        out += [("healthy", [r for r in rows if r["group"] == "healthy"]),
                ("pathological", [r for r in rows if r["group"] != "healthy"])]
    return out


def tool_table(rows, pre, tools):
    n, nv, nu = total(rows, f"{pre}|n"), total(rows, f"{pre}|n_v"), total(rows, f"{pre}|n_u")
    out = {"units": len(rows), "frames": n, "ref_voiced": nv, "ref_unvoiced": nu, "excluded": total(rows, f"{pre}|n_x")}
    for t in tools:
        mi, fa = total(rows, f"{pre}|{t}_miss"), total(rows, f"{pre}|{t}_fa")
        out[t] = {"misses": mi, "false_alarms": fa, "vde": (mi + fa) / n if n else None,
                  "miss_rate": mi / nv if nv else None, "false_alarm_rate": fa / nu if nu else None}
    return out


def rule_table(rows, name):
    k = {s: total(rows, f"{name}|{s}") for s in ("n", "pubV", "pubU", "ruleU_pubV", "ruleU_pubV_edge",
                                                       "ruleV_pubU", "ruleV_pubU_edge", "ruleX")}
    k["units"] = len(rows)
    k["disagreement"] = (k["ruleU_pubV"] + k["ruleV_pubU"]) / k["n"] if k["n"] else None
    return k


def tables(corpus, rows, tools):
    ok = [r for r in rows if not r.get("skip")]
    sel = {"kept at 90 %": lambda r: r["keep90"] == 1, "kept at 80 %": lambda r: r["keep80"] == 1,
           "all units": lambda r: True}
    out = {"units": len(rows), "skipped": len(rows) - len(ok), "kept90": total(ok, "keep90"),
           "kept80": total(ok, "keep80"),
           "median_agreement": sorted(r["agree"] for r in ok)[len(ok) // 2] if ok else None,
           "egg": {s: {g: tool_table([r for r in rs if f(r)], "egg", tools) for g, rs in subsets(ok, corpus)}
                   for s, f in list(sel.items())[:2]}}
    if corpus in ("ptdb", "keele", "keele_sent"):
        for suffix in ("", "_measured"):
            out[f"published{suffix}"] = {
                s: {g: tool_table([r for r in rs if f(r)], f"pub{suffix}", tools) for g, rs in subsets(ok, corpus)}
                for s, f in sel.items() if s != "kept at 80 %"}
            out[f"rule_vs_published{suffix}"] = {
                s: {g: rule_table([r for r in rs if f(r)], f"rule_vs_pub{suffix}") for g, rs in subsets(ok, corpus)}
                for s, f in sel.items()}
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("corpus", nargs="+", choices=CORPORA)
    ap.add_argument("cache", type=Path)
    ap.add_argument("--cli", action="append", required=True, help="NAME=path of an openphon CLI build")
    ap.add_argument("--out", default="egg_voicing.json")
    ap.add_argument("--jobs", type=int)
    args = ap.parse_args()
    binaries = pc.builds(args.cli)
    tools = list(binaries) + ["Praat"]
    sources = pc.validation_sources("egg_voicing.py", "egg_corpora.py", "egg_check.py", "reference_positions.json")
    before = {p: pc.sha256(p) for p in sources}
    report = {**pc.header(binaries, sources), "corpora": {}}
    for corpus in args.corpus:
        with tempfile.TemporaryDirectory(prefix="openphon_egg_voicing_") as tmp:
            fn, js = jobs(corpus, args.cache, binaries, tmp)
            with ProcessPoolExecutor(args.jobs) as ex:
                res = list(ex.map(fn, js, chunksize=1 if corpus == "avid" else 4))
        rows = [r for rs in res for r in rs] if corpus == "avid" else res
        source = pc.CORPUS_INFO[{"keele_sent": "keele", "svd_vowel": "svd", "svd_phrase": "svd"}.get(corpus, corpus)]
        report["corpora"][corpus] = {**source, **tables(corpus, rows, tools), "per_unit": rows}
    pc.check_sources(before)
    pc.write_report(args.out, report)
    for corpus, d in report["corpora"].items():
        print(f"{corpus}: {d['units']} units, {d['skipped']} skipped, "
              f"kept at 90 % {d['kept90']}, at 80 % {d['kept80']}")
        for g, t in d["egg"]["kept at 90 %"].items():
            if not t["units"]:
                continue
            print(f"  EGG-derived, kept at 90 %, {g}: {t['units']} units, {t['frames']:,} frames "
                  f"({t['ref_voiced']:,} V / {t['ref_unvoiced']:,} U; {t['excluded']:,} X): "
                  + "; ".join(f"{k} {100 * t[k]['vde']:.2f} % (miss {t[k]['misses']:,}, FA {t[k]['false_alarms']:,})"
                              for k in tools))
        for name, times in (("published", "documented times"), ("published_measured", "measured times")):
            for g, t in d.get(name, {}).get("kept at 90 %", {}).items():
                if t["units"]:
                    print(f"  published, {times}, kept at 90 %, {g}: {t['frames']:,} frames: "
                          + "; ".join(f"{k} {100 * t[k]['vde']:.2f} %" for k in tools))
    print(f"Report: {args.out}")


if __name__ == "__main__":
    main()
