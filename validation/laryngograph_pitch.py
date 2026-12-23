"""F0 and voicing of openphon builds and Praat against published
laryngograph references.

The builds' `pitch` command and Praat's To Pitch (ac), at 10 ms and 75-600 Hz,
are read on ptdb, keele and fda (pitch_corpora.py) in two ways: `documented`,
at the frame times of the corpus, through gridalign.sample_onto; and
`measured`, at the instant that the reference describes on the speech signal
(reference_positions.json), by cutting the start of the recording. --shift
moves the second. The report gives voicing error, gross F0 error above 20 %
with its octave parts and fine error in cents, by corpus and sex.

Usage: laryngograph_pitch.py CORPUS [CORPUS ...] CACHE --cli NAME=PATH
           [--cli NAME=PATH ...] [--shift MS] [--out FILE] [--jobs N]
"""
import argparse
import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import gridalign  # noqa: E402
import pitch_corpora as pc  # noqa: E402

CORPORA = ("ptdb", "keele", "fda")
READINGS = ("documented", "measured")
FDA_MARGIN = 0.03  # s, no reference within it of either end in the measured reading
GROSS = 0.2
KEYS = ("n_scored", "n_ref_voiced", "n_ref_unvoiced", "misses", "false_alarms", "n_both_voiced",
        "gross", "oct_down", "oct_up", "fine_n")


def counts(ref_v, f_ref, tool_v, f_tool):
    """Frame counts of one tool against one yardstick, and the fine errors
    in cents."""
    both = ref_v & tool_v
    r = np.where(both, f_tool / np.where(f_ref > 0, f_ref, 1.0), np.nan)
    gross = both & (np.abs(r - 1.0) > GROSS)
    down = gross & (np.abs(r - 0.5) <= 0.1)
    up = gross & (np.abs(r - 2.0) <= 0.4)
    fine = both & ~gross
    return {"n_scored": int(len(ref_v)), "n_ref_voiced": int(ref_v.sum()), "n_ref_unvoiced": int((~ref_v).sum()),
            "misses": int((ref_v & ~tool_v).sum()), "false_alarms": int((~ref_v & tool_v).sum()),
            "n_both_voiced": int(both.sum()), "gross": int(gross.sum()), "oct_down": int(down.sum()),
            "oct_up": int(up.sum()), "fine_n": int(fine.sum())}, np.abs(1200.0 * np.log2(r[fine]))


def rates(k, cents):
    d = dict(k)
    d["vde"] = (k["misses"] + k["false_alarms"]) / k["n_scored"] if k["n_scored"] else None
    d["voiced_recall"] = (k["n_ref_voiced"] - k["misses"]) / k["n_ref_voiced"] if k["n_ref_voiced"] else None
    d["false_alarm_rate"] = k["false_alarms"] / k["n_ref_unvoiced"] if k["n_ref_unvoiced"] else None
    d["gpe"] = k["gross"] / k["n_both_voiced"] if k["n_both_voiced"] else None
    d["fine_median_cents"] = float(np.median(cents)) if len(cents) else None
    d["fine_p90_cents"] = float(np.percentile(cents, 90)) if len(cents) else None
    return d


def interp_track(t_src, f_src, grid, sampled, present):
    """F0 at the grid times, interpolated between two voiced frames, else the
    sampled frame's value."""
    out = sampled.copy()
    if len(t_src) < 2:
        return out
    step = float(np.median(np.diff(t_src)))
    j0 = np.floor((grid - t_src[0]) / step).astype(int)
    ok = present & (j0 >= 0) & (j0 + 1 < len(t_src))
    j = np.clip(j0, 0, len(t_src) - 2)
    a, b = f_src[j], f_src[j + 1]
    w = (grid - t_src[j]) / (t_src[j + 1] - t_src[j])
    both = ok & (a > 0) & (b > 0) & (sampled > 0)
    out[both] = (a + w * (b - a))[both]
    return out


def reference(corpus, item, tr):
    """Grid, reference F0 and code (V, U, X) for one item."""
    if corpus == "ptdb":
        grid, f_ref, code = pc.ptdb_reference(item["ref"])
    elif corpus == "keele":
        grid, f_ref, code = pc.keele_reference(item["ref"])
    else:
        t_first = next(iter(tr.values()))[0]
        origin = gridalign.balanced_origin([t_first[0], tr["Praat"][0][0]], pc.STEP)
        n, sr = pc.wav_frames(item["wav"])
        grid = gridalign.canonical_grid(float(f"{n / sr:.6f}"), pc.STEP, origin)
        f_ref, code = pc.fda_on_grid(pc.fda_sections(item["ref"]), grid)
    return grid, f_ref, code


def documented(corpus, item, binaries):
    """Reference F0 and code, and {tool: (voicing value, F0, covered)}, read
    as the corpus documents its frame times."""
    tr = pc.tracks(binaries, item["wav"])
    grid, f_ref, code = reference(corpus, item, tr)
    read = {}
    for name, (t, f) in tr.items():
        s, present, _ = gridalign.sample_onto(t, f, grid)
        read[name] = (s, interp_track(t, f, grid, s, present), present)
    return f_ref, code, read


def measured(corpus, item, binaries, position):
    """The same, read at the documented times plus `position` in s."""
    if corpus == "fda":
        n, sr = pc.wav_frames(item["wav"])
        times = np.arange(FDA_MARGIN, n / sr - FDA_MARGIN, pc.STEP)
        f_ref, code = pc.fda_on_grid(pc.fda_sections(item["ref"]), times)
    else:
        times, f_ref, code = reference(corpus, item, None)
    values = pc.tracks_at(binaries, item["wav"], times + position)
    return f_ref, code, {name: (np.nan_to_num(f), np.nan_to_num(f), np.isfinite(f)) for name, f in values.items()}


def tally(f_ref, code, read):
    """Counts of every tool, and of every build against Praat."""
    covered = np.logical_and.reduce([p for _, _, p in read.values()])
    defined = code != "X"
    keep = defined & covered
    ref_v = code[keep] == "V"
    out = {"n_ref_frames": int(len(code)), "n_uncertain": int((~defined).sum()),
           "n_uncovered": int((defined & ~covered).sum()), "tools": {}}
    pv, pf = read["Praat"][0][keep] > 0, read["Praat"][1][keep]
    for name, (s, f, _) in read.items():
        out["tools"][name] = counts(ref_v, f_ref[keep], s[keep] > 0, f[keep])
        if name != "Praat":
            out["tools"][f"{name}_vs_Praat"] = counts(pv, pf, s[keep] > 0, f[keep])
    return out


def score_item(job):
    corpus, item, binaries, position = job
    out = {"documented": tally(*documented(corpus, item, binaries)),
           "measured": tally(*measured(corpus, item, binaries, position))}
    if corpus == "keele":
        out["uncertain_voice_data"], out["uncertain_lx_data"] = pc.keele_uncertain_kinds(item["ref"])
    return out


def items(corpus, cache):
    if corpus == "ptdb":
        data = pc.fetch_ptdb(cache, ("MIC", "REF"))
        return [{"id": u, "speaker": d["speaker"], "sex": d["sex"], "wav": d["MIC"], "ref": d["REF"]}
                for u, d in data.items()]
    if corpus == "keele":
        return [{"id": u, "speaker": u[:2], "sex": d["sex"], "wav": d["speech"], "ref": d["ref"]}
                for u, d in pc.fetch_keele(cache).items()]
    return [{"id": d["id"], "speaker": d["speaker"], "sex": d["sex"], "wav": d["wav"], "ref": d["fx"]}
            for d in pc.fetch_fda(cache)]


def pool(results, metas):
    acc, cents = {}, {}
    for meta, res in zip(metas, results):
        for tool, (k, c) in res["tools"].items():
            for grp in (meta["sex"], "all"):
                a = acc.setdefault(grp, {}).setdefault(tool, dict.fromkeys(KEYS, 0))
                for key in KEYS:
                    a[key] += k[key]
                cents.setdefault((grp, tool), []).append(c)
    return {grp: {tool: rates(a, np.concatenate(cents[(grp, tool)])) for tool, a in tools.items()}
            for grp, tools in acc.items()}


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("corpus", nargs="+", choices=CORPORA)
    ap.add_argument("cache", type=Path)
    ap.add_argument("--cli", action="append", required=True, help="NAME=path of an openphon CLI build")
    ap.add_argument("--shift", type=float, default=0.0, help="ms added to every measured position")
    ap.add_argument("--out", default="laryngograph_pitch.json")
    ap.add_argument("--jobs", type=int)
    args = ap.parse_args()
    binaries = pc.builds(args.cli)
    sources = pc.validation_sources("laryngograph_pitch.py", "reference_positions.json")
    before = {p: pc.sha256(p) for p in sources}
    report = {**pc.header(binaries, sources), "shift_ms": args.shift, "corpora": {},
              "pooled": {r: {} for r in READINGS}, "per_file": []}
    for corpus in args.corpus:
        its = items(corpus, args.cache)
        position = {s: p + args.shift / 1000 for s, (_, p) in pc.reference_positions(corpus).items()}
        with ProcessPoolExecutor(args.jobs) as ex:
            res = list(ex.map(score_item, [(corpus, it, binaries, position[it["speaker"]]) for it in its], chunksize=8))
        report["corpora"][corpus] = {
            **pc.CORPUS_INFO[corpus], "n_items": len(its),
            "position_ms": {s: round(1000 * p, 3) for s, p in position.items()},
            **{k: {r: sum(x[r][f"n_{k}"] for x in res) for r in READINGS} for k in ("uncertain", "uncovered")}}
        for r in READINGS:
            report["pooled"][r][corpus] = pool([x[r] for x in res], its)
        for it, r in zip(its, res):
            report["per_file"].append({
                "corpus": corpus, "id": it["id"], "speaker": it["speaker"], "sex": it["sex"],
                "audio_sha256": pc.sha256(it["wav"]), "reference_sha256": pc.sha256(it["ref"]),
                **{k: v for k, v in r.items() if k not in READINGS},
                **{k: {**r[k], "tools": {t: c for t, (c, _) in r[k]["tools"].items()}} for k in READINGS}})
    pc.check_sources(before)
    report["rules"] = {
        "frames": "reference voiced or unvoiced and covered by every build and Praat",
        "documented": "at the corpus's frame times; tracks sampled by gridalign.sample_onto, F0 interpolated "
                      "between the bracketing frames when both are voiced",
        "measured": "at the frame times plus position_ms, by speaker; the recording is cut at the start so that "
                    "a frame of each tracker falls there",
        "gpe": "|f/f_ref - 1| > 0.2 on frames both voiced; octave down |f/f_ref - 0.5| <= 0.1, up |f/f_ref - 2| <= 0.4",
        "praat": "To Pitch (ac), 10 ms, 75-600 Hz, otherwise standard"}
    pc.write_report(args.out, report)
    for reading in READINGS:
        for corpus, groups in report["pooled"][reading].items():
            for grp in ("female", "male", "all"):
                for tool, r in groups[grp].items():
                    print(f"{reading:10s} {corpus:5s} {grp:6s} {tool:18s} VDE {100 * r['vde']:5.2f} % "
                          f"(misses {r['misses']:,}, false alarms {r['false_alarms']:,} of {r['n_scored']:,})  "
                          f"GPE {100 * r['gpe']:5.2f} % (down {r['oct_down']:,}, up {r['oct_up']:,})  "
                          f"fine median {r['fine_median_cents']:.1f} cents")
    print(f"Report: {args.out}")


if __name__ == "__main__":
    main()
