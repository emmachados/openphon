"""Compare openphon's tracks with Praat's references: the release gate.

For every WAV in wavs/ with references in refs/, runs the tracks_csv example
and computes the voicing agreement, the median |dF0| on frames voiced in both
and the errors of F1 to F3 where both report a value. The gates read the
unfiltered formant track, the default of the app; the track with the 400 Hz
bandwidth filter is scored beside it. Rows by file are diagnostic.

The targets are GATES and REAL_GATES. Exit code 0 if all gates pass.
"""

import csv
import json
import math
import os
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

import gridalign
import formant_evidence

HERE = Path(__file__).parent
WAVS = HERE / "wavs"
REFS = HERE / "refs"
CORE = HERE.parent / "core"

MATCH_TOL_S = 0.005

# Arguments of tracks_csv for each formant track.
FORMANT_TRACKS = {"unfiltered": ["raw"], "filtered": []}
MAX_BANDWIDTH_HZ = 400.0

# Known F0 of the synthetic files (synthesize.py). The truth of the jittered
# file is its nominal F0.
from synthesize import VOWELS  # noqa: E402

TRUTH_F0 = {name: (lambda t, f=f0: f) for name, f0, _ in VOWELS}
TRUTH_F0["male_a_glide_100_200"] = lambda t: 100.0 + (200.0 - 100.0) * t / 1.5
TRUTH_F0["male_a_110_snr20"] = lambda t: 110.0
TRUTH_F0["male_a_110_snr10"] = lambda t: 110.0
TRUTH_F0["male_a_80_jitter2"] = lambda t: 80.0
TRUTH_F0["male_a_110_natural"] = lambda t: 110.0
TRUTH_F0["female_a_210_natural"] = lambda t: 210.0
TRUTH_F0["ba_110"] = lambda t: 110.0
TRUTH_F0["ai_diphthong_120"] = lambda t: 120.0
TRUTH_F0["male_a_110_sr16k"] = lambda t: 110.0
TRUTH_F0["male_a_110_sr48k"] = lambda t: 110.0

# Unvoiced by construction: no F0 comparison applies.
TRUTH_UNVOICED = {"whisper_a"}

# Known formant poles of the synthetic files. The resonators of synthesize.py
# have their poles at the synthesis frequencies; the spectral peaks lie
# slightly below.
_MALE_A = (700.0, 1220.0, 2600.0, 3500.0)
_FEMALE_A = (850.0, 1220.0, 2810.0, 3900.0)


def _static(*fs):
    return lambda t: fs


FORMANT_TRUTH = {name: _static(*[f for f, _bw in fs[:4]])
                 for name, _f0, fs in VOWELS}
for _stem in ("male_a_glide_100_200", "male_a_110_snr20", "male_a_110_snr10",
              "male_a_80_jitter2", "male_a_110_natural", "male_a_110_sr16k",
              "male_a_110_sr48k", "whisper_a"):
    FORMANT_TRUTH[_stem] = _static(*_MALE_A)
FORMANT_TRUTH["female_a_210_natural"] = _static(*_FEMALE_A)
# F1 and F2 glide from a stop locus over the first 80 ms.
FORMANT_TRUTH["ba_110"] = lambda t: (
    250.0 + (700.0 - 250.0) * min(t / 0.08, 1.0),
    900.0 + (1220.0 - 900.0) * min(t / 0.08, 1.0),
    2600.0, 3500.0)
# F1 and F2 glide over the whole 0.8 s.
FORMANT_TRUTH["ai_diphthong_120"] = lambda t: (
    700.0 + (300.0 - 700.0) * t / 0.8,
    1220.0 + (2300.0 - 1220.0) * t / 0.8,
    2600.0, 3500.0)

# Frames nearer than this to the ends are not scored against the truth: no
# tracker has a full window there.
TRUTH_MARGIN_S = 0.05

GATES = {
    "voicing_agreement_pct": 99.0,
    "f0_median_dev_hz": 2.0,
    "f1_rmse_hz": 150.0,
    "f2_rmse_hz": 250.0,
    "f3_rmse_hz": 350.0,
}

# Targets for agreement with Praat on real speech, which has no ground truth.
# Those of the formants are about 3 % of the nominal frequency, the classical
# difference limen, and apply to medians, because swapped pole labels dominate
# the RMSE.
REAL_GATES = {
    "voicing_agreement_pct": 90.0,
    "f0_median_dev_hz": 2.0,
    "f1_median_dev_hz": 15.0,
    "f2_median_dev_hz": 45.0,
    "f3_median_dev_hz": 75.0,
}


def read_csv(path):
    with open(path, newline="") as f:
        rows = list(csv.reader(f))
    header, data = rows[0], rows[1:]
    cols = {name: np.array([float(r[i]) for r in data]) for i, name in enumerate(header)}
    return cols


def match_frames(t_ref, t_got):
    """Indices (i_ref, i_got) of frames within MATCH_TOL_S of each other."""
    pairs = []
    j = 0
    for i, t in enumerate(t_ref):
        while j + 1 < len(t_got) and abs(t_got[j + 1] - t) < abs(t_got[j] - t):
            j += 1
        if len(t_got) and abs(t_got[j] - t) <= MATCH_TOL_S:
            pairs.append((i, j))
    return pairs


def match_coverage(t_ref, t_got, pairs):
    """How much of a comparison the frame matching kept.

    When two grids are offset by almost MATCH_TOL_S, rounding decides which
    frames survive, and one `got` frame can answer for two of `ref`.
    """
    offsets = [abs(t_got[j] - t_ref[i]) for i, j in pairs]
    return {
        "n_ref": int(len(t_ref)),
        "n_got": int(len(t_got)),
        "n_matched": int(len(pairs)),
        "n_got_distinct": int(len({j for _, j in pairs})),
        "matched_pct": round(100.0 * len(pairs) / max(len(t_ref), 1), 3),
        "median_offset_ms": round(1000.0 * float(np.median(offsets)), 4)
                            if offsets else float("nan"),
        "max_offset_ms": round(1000.0 * float(np.max(offsets)), 4)
                         if offsets else float("nan"),
    }


def truth_scores(stem, times, f0):
    """Score a pitch track against the known synthesis F0, away from the edges.

    Returns (voiced_recall_pct, median_dev_hz, gross_err_pct), or None for
    files without a truth entry. A gross error is over 20 % off.
    """
    fn = TRUTH_F0.get(stem)
    if fn is None and stem not in TRUTH_UNVOICED:
        return None
    interior = (times >= TRUTH_MARGIN_S) & (times <= times.max() - TRUTH_MARGIN_S)
    t, f = times[interior], f0[interior]
    if not len(t):
        return None
    voiced = f > 0
    if stem in TRUTH_UNVOICED:
        # Column reads as "voiced %": for these files 0 is perfect.
        return 100.0 * np.mean(voiced), float("nan"), float("nan")
    recall = 100.0 * np.mean(voiced)
    truth = np.array([fn(x) for x in t[voiced]])
    devs = np.abs(f[voiced] - truth)
    med = float(np.median(devs)) if len(devs) else float("nan")
    gross = 100.0 * np.mean(devs / truth > 0.2) if len(devs) else float("nan")
    return recall, med, gross


# Above any plausible frequency error: a pole is left unmatched only for want
# of a candidate.
MISSING_COST_HZ = 1e6


def assign_poles(reported, truth):
    """Order-preserving one-to-one assignment of true poles to reported ones.

    A spurious pole takes the label of the resonance above it and shifts the
    rest; the assignment separates that from estimation error. It minimises the
    absolute frequency error and never drops a match for being large.

    Returns, for each true pole, an index into `reported` or None.
    """
    n_t, n_r = len(truth), len(reported)
    INF = float("inf")
    # best[i][j]: cost of placing truth[i:] within reported[j:]
    best = [[INF] * (n_r + 1) for _ in range(n_t + 1)]
    move = [[None] * (n_r + 1) for _ in range(n_t + 1)]
    for j in range(n_r + 1):
        best[n_t][j] = 0.0
    for i in range(n_t - 1, -1, -1):
        for j in range(n_r, -1, -1):
            options = [(MISSING_COST_HZ + best[i + 1][j], "miss")]
            if j < n_r:
                options.append((abs(reported[j] - truth[i]) + best[i + 1][j + 1],
                                "take"))
                options.append((best[i][j + 1], "skip"))
            best[i][j], move[i][j] = min(options, key=lambda o: o[0])
    out, i, j = [], 0, 0
    while i < n_t:
        m = move[i][j]
        if m == "take":
            out.append(j)
            i += 1
            j += 1
        elif m == "skip":
            j += 1
        else:
            out.append(None)
            i += 1
    return out


def formant_truth_scores(stem, times, F, n_cols=3):
    """Score a formant track against the known synthesis poles.

    `F` maps k to Hz on `times`, zero where nothing was reported; `n_cols` is
    the number of pole columns. `labelled` compares column Fk with the k-th
    pole, `assigned` each pole with the one that assign_poles() gives it, and
    `pct_label_shift` is how often the two differ.
    """
    fn = FORMANT_TRUTH.get(stem)
    if fn is None or not len(times):
        return None
    interior = ((times >= TRUTH_MARGIN_S)
                & (times <= times.max() - TRUTH_MARGIN_S))
    t = times[interior]
    if not len(t):
        return None
    n_true = len(fn(t[0]))

    def summarise(err):
        return {
            "n": int(len(err)),
            "median_abs_err_hz": float(np.median(np.abs(err))),
            "rmse_hz": float(np.sqrt(np.mean(err ** 2))),
            "median_signed_err_hz": float(np.median(err)),
        }

    labelled_err = {k: [] for k in range(1, n_true + 1)}
    assigned_err = {k: [] for k in range(1, n_true + 1)}
    missing = {k: 0 for k in range(1, n_true + 1)}
    n_shift = n_unmatched = n_frames = 0
    for idx, x in enumerate(t):
        truth = fn(x)
        row = [F[k][interior][idx] for k in range(1, n_cols + 1)]
        for k in range(1, min(n_true, n_cols) + 1):
            if row[k - 1] > 0:
                labelled_err[k].append(row[k - 1] - truth[k - 1])
            else:
                missing[k] += 1
        slots = [j for j, v in enumerate(row) if v > 0]
        present = [row[j] for j in slots]
        pick = assign_poles(present, truth)
        n_frames += 1
        # A shifted label has an estimate under another name; a missing pole
        # has none.
        if any(j is not None and slots[j] != k for k, j in enumerate(pick)):
            n_shift += 1
        if any(j is None for j in pick):
            n_unmatched += 1
        for k, j in enumerate(pick, start=1):
            if j is not None:
                assigned_err[k].append(present[j] - truth[k - 1])

    out = {"pct_label_shift": (100.0 * n_shift / n_frames) if n_frames else
           float("nan"),
           "pct_pole_unmatched": (100.0 * n_unmatched / n_frames) if n_frames
           else float("nan"),
           "n_frames": n_frames, "labelled": {}, "assigned": {}}
    for k in range(1, n_true + 1):
        if labelled_err[k]:
            out["labelled"][f"F{k}"] = summarise(np.array(labelled_err[k]))
            out["labelled"][f"F{k}"]["n_missing"] = missing[k]
        if assigned_err[k]:
            out["assigned"][f"F{k}"] = summarise(np.array(assigned_err[k]))
    return out if out["labelled"] else None


def frame_voiced_mask(times, rp, gp):
    """Whether both trackers voice the nearest pitch frame, within 6 ms, at
    each formant-frame time."""

    def voiced_at(track_t, track_v, t):
        i = int(np.searchsorted(track_t, t))
        i = min(max(i, 0), len(track_t) - 1)
        if i > 0 and abs(track_t[i - 1] - t) < abs(track_t[i] - t):
            i -= 1
        return bool(track_v[i]) if abs(track_t[i] - t) <= 0.006 else False

    rv, gv = rp["f0_hz"] > 0, gp["f0_hz"] > 0
    return np.array([
        voiced_at(rp["time_s"], rv, t) and voiced_at(gp["time_s"], gv, t)
        for t in times
    ])


def build_core_binary():
    subprocess.run(
        ["cargo", "build", "--release", "--example", "tracks_csv"],
        cwd=CORE,
        check=True,
        capture_output=True,
    )
    exe = "tracks_csv.exe" if os.name == "nt" else "tracks_csv"
    return CORE / "target" / "release" / "examples" / exe


def operating_point(exe, env=None):
    """The settings a tracks_csv build applies, asked of the build itself."""
    params = json.loads(subprocess.run(
        [str(exe), "--params"], check=True, capture_output=True,
        env=env, text=True).stdout)
    limit = params.pop("formant_max_bandwidth_hz")
    if limit != MAX_BANDWIDTH_HZ:
        raise ValueError(f"The bandwidth filter's limit is {limit} Hz, not {MAX_BANDWIDTH_HZ}")
    return {**params, "formant_filter_max_bandwidth_hz": limit}


def write_tracks(exe, wav, outdir, track, env=None):
    """Write both CSVs of a recording; return its `track` formants."""
    subprocess.run([str(exe), str(wav), str(outdir), *FORMANT_TRACKS[track]],
                   check=True, capture_output=True, env=env)
    cols = read_csv(Path(outdir) / f"{Path(wav).stem}.formant.csv")
    if track == "filtered" and any(np.any(cols[f"b{k}_hz"] > MAX_BANDWIDTH_HZ)
                                   for k in range(1, 6)):
        raise ValueError(f"The filtered track of {Path(wav).stem} holds a bandwidth over the limit")
    return cols


def main(argv=None):
    import argparse

    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument(
        "--split", choices=["all", "calib", "eval"], default="all",
        help="part of the public recordings to score: 'calib' for tuning, "
             "'eval' for the checks, 'all' for both (see split.py)")
    ap.add_argument(
        "--unvoiced-cost", type=float, default=None,
        help="cost of the unvoiced candidate for this run; unset, the default "
             "applies")
    ap.add_argument(
        "--json", dest="json_out", default=None,
        help="write the aggregates, per-file rows and ground-truth rows to "
             "this path as JSON, so callers parse structure rather than text.")
    ap.add_argument(
        "--report-only", nargs="+", default=["real"], metavar="TIER[:METRIC]",
        help="score and print these checks without failing on them: a tier, or"
             " one metric of it, as in 'public:voicing_agreement_pct' "
             "(default: the spontaneous tier)")
    ap.add_argument(
        "--dump-devs", dest="dump_devs", default=None,
        help="write the absolute formant deviations of each recording to "
             "DIR/<stem>.json; do not publish them if the audio is private")
    ap.add_argument(
        "--tracks-csv", type=Path, default=None,
        help="score this tracks_csv build, for example an older release's, "
             "instead of building the current core")
    args = ap.parse_args(argv)

    exe = args.tracks_csv.resolve() if args.tracks_csv else build_core_binary()
    outdir = Path(tempfile.mkdtemp(prefix="openphon_val_"))

    env = dict(os.environ)
    if args.unvoiced_cost is not None:
        env["OPENPHON_UNVOICED_COST"] = repr(float(args.unvoiced_cost))
        print(f"unvoiced candidate cost overridden to "
              f"{args.unvoiced_cost} CMNDF\n")

    params = operating_point(exe, env)
    print(f"openphon operating point: {params}\n")
    track_evidence = formant_evidence.AgreementEvidence()
    track_truth = []
    matched_filter_evidence = formant_evidence.AgreementEvidence()
    selection_controls = {}

    if args.dump_devs:
        Path(args.dump_devs).mkdir(parents=True, exist_ok=True)

    def new_acc():
        return {
            "agree_num": 0,
            "agree_den": 0,
            # Frames that only one of the programs voiced.
            "openphon_only": 0,
            "praat_only": 0,
            "both_voiced_n": 0,
            "f0_devs": [],
            "formant_dev": {1: [], 2: [], 3: []},
            "rows": [],
        }

    # Accumulators by tier. Entries "<tier>:<corpus>" appear on demand and are
    # diagnostic.
    acc = {tier: new_acc() for tier in ("synth", "real", "public", "stress")}

    # Frame-matching coverage of every comparison.
    coverage = []

    # wavs/ is the synthetic benchmark, wavs/real/ holds local recordings that
    # are never committed, and wavs/stress/ noisy or jittered signals that are
    # left out of the gates.
    gated = sorted(WAVS.glob("*.wav"))
    real = sorted((WAVS / "real").glob("*.wav"))
    public = sorted((WAVS / "public").glob("*.wav"))
    stress = sorted((WAVS / "stress").glob("*.wav"))
    if not gated:
        print("no benchmark WAVs; run synthesize.py first")
        return 1

    if args.split != "all":
        # Only the public tier is partitioned: the secondary one has 8
        # speakers.
        from split import half_for, partition, speaker_of

        def restrict(wavs, label):
            if not wavs:
                return wavs
            assignment = partition([w.stem for w in wavs])
            kept = [w for w in wavs if half_for(w.stem, assignment) == args.split]
            speakers = sorted({speaker_of(w.stem) for w in kept})
            print(f"{label} restricted to '{args.split}' half: "
                  f"{len(kept)} recordings, {len(speakers)} speakers")
            return kept

        public = restrict(public, "public tier (gated)")
        print()

    # The manifest names the corpus of each clip.
    public_corpus = {}
    manifest = WAVS / "public" / "manifest.csv"
    if public and manifest.exists():
        with open(manifest, encoding="utf-8", newline="") as f:
            public_corpus = {r["stem"]: r["corpus"] for r in csv.DictReader(f)}

    truth_rows = []
    formant_truth_rows = []

    for wav in gated + real + public + stress:
        tier = "synth" if wav.parent == WAVS else wav.parent.name
        sub = "" if tier == "synth" else f"{tier}/"
        ref_pitch = REFS / f"{sub}{wav.stem}.pitch.csv"
        ref_formant = REFS / f"{sub}{wav.stem}.formant.csv"
        if not ref_pitch.exists() or not ref_formant.exists():
            print(f"skipping {wav.stem}: no references (run generate_references.py)")
            continue
        gf = write_tracks(exe, wav, outdir, "unfiltered", env)

        # The real tiers also accumulate by corpus.
        targets = [acc[tier]]
        corpus = None
        if tier == "real":
            from split import corpus_of
            corpus = corpus_of(wav.stem)
        elif tier == "public":
            corpus = public_corpus.get(wav.stem)
        if corpus:
            targets.append(acc.setdefault(f"{tier}:{corpus}", new_acc()))

        a = acc[tier]
        rp, gp = read_csv(ref_pitch), read_csv(outdir / f"{wav.stem}.pitch.csv")
        # Both tracks on one grid at the centre of their phases (gridalign.py).
        dur = max(rp["time_s"][-1], gp["time_s"][-1]) + gridalign.STEP_S / 2
        tg, samp, pres, gstats = gridalign.align_tracks(
            {"praat": (rp["time_s"], rp["f0_hz"]),
             "openphon": (gp["time_s"], gp["f0_hz"])}, dur)
        keep = pres["praat"] & pres["openphon"]
        cov_pitch = {"n_ref": int(len(rp["time_s"])),
                     "n_got": int(len(gp["time_s"])),
                     "n_grid": int(len(tg)),
                     "n_matched": int(np.sum(keep)),
                     "matched_pct": round(
                         100.0 * np.sum(keep) / max(len(rp["time_s"]), 1), 3),
                     "offsets_ms": {k: v["median_offset_ms"]
                                    for k, v in gstats.items()}}
        ref_v = samp["praat"][keep]
        got_v = samp["openphon"][keep]
        both_voiced = (ref_v > 0) & (got_v > 0)
        agree = (ref_v > 0) == (got_v > 0)
        file_agree = 100.0 * np.mean(agree) if len(agree) else 0.0
        devs = np.abs(ref_v[both_voiced] - got_v[both_voiced])
        for t in targets:
            t["agree_num"] += int(np.sum(agree))
            t["agree_den"] += len(agree)
            t["openphon_only"] += int(np.sum((got_v > 0) & (ref_v <= 0)))
            t["praat_only"] += int(np.sum((ref_v > 0) & (got_v <= 0)))
            t["both_voiced_n"] += int(np.sum(both_voiced))
            t["f0_devs"].extend(devs)

        rf = read_csv(ref_formant)
        ff = write_tracks(exe, wav, outdir, "filtered", env)
        if not np.array_equal(ff["time_s"], gf["time_s"]):
            raise ValueError(f"Unfiltered and filtered frame grids differ: {wav.stem}")
        fdur = max(rf["time_s"][-1], gf["time_s"][-1]) + gridalign.STEP_S / 2
        forigin = gridalign.balanced_origin([rf["time_s"][0], gf["time_s"][0]])
        ftg = gridalign.canonical_grid(fdur, gridalign.STEP_S, forigin)
        fsamp, fpres, foff = {}, {}, {}
        for who, cols in (("praat", rf), ("openphon", gf)):
            fsamp[who], fpres[who] = {}, None
            for k in (1, 2, 3):
                s, p, off = gridalign.sample_onto(
                    cols["time_s"], cols[f"f{k}_hz"], ftg)
                fsamp[who][k] = s
                fpres[who] = p if fpres[who] is None else (fpres[who] & p)
            foff[who] = round(1000.0 * float(np.nanmedian(off)), 4)
        fkeep = fpres["praat"] & fpres["openphon"]
        cov_formant = {"n_ref": int(len(rf["time_s"])),
                       "n_got": int(len(gf["time_s"])),
                       "n_grid": int(len(ftg)),
                       "n_matched": int(np.sum(fkeep)),
                       "matched_pct": round(
                           100.0 * np.sum(fkeep) / max(len(rf["time_s"]), 1), 3),
                       "offsets_ms": foff}
        coverage.append({"stem": wav.stem, "tier": tier,
                         "pitch": cov_pitch, "formant": cov_formant})
        for what, cov in (("pitch", cov_pitch), ("formant", cov_formant)):
            if cov["matched_pct"] < 99.0:
                print(f"    {wav.stem} {what}: matched "
                      f"{cov['n_matched']}/{cov['n_ref']} "
                      f"({cov['matched_pct']:.1f}%), offsets "
                      f"{cov['offsets_ms']}")
        # On real speech, only frames that both trackers voice: elsewhere the
        # LPC poles fit noise. Synthetic files are speech throughout.
        if tier in ("real", "public"):
            voiced_mask = frame_voiced_mask(ftg[fkeep], rp, gp)
        else:
            voiced_mask = np.ones(int(np.sum(fkeep)), dtype=bool)
        filtered_sampled = {k: gridalign.sample_onto(
            ff["time_s"], ff[f"f{k}_hz"], ftg)[0][fkeep] for k in (1, 2, 3)}
        track_evidence.add(
            wav.stem, tier, {k: fsamp["praat"][k][fkeep] for k in (1, 2, 3)},
            {"unfiltered": {k: fsamp["openphon"][k][fkeep] for k in (1, 2, 3)},
             "filtered": filtered_sampled}, voiced_mask, cov_formant)
        # The same selection rule on both sides.
        reference_frequencies = np.column_stack([rf[f"f{k}_hz"] for k in range(1, 6)])
        if any(f"b{k}_hz" not in rf for k in range(1, 6)):
            raise ValueError("Reference bandwidths missing; regenerate references")
        reference_bandwidths = np.column_stack([rf[f"b{k}_hz"] for k in range(1, 6)])
        filtered_reference, reference_slots = formant_evidence.filter_candidates(
            reference_frequencies, reference_bandwidths, MAX_BANDWIDTH_HZ)
        matched_reference = {k: gridalign.sample_onto(
            rf["time_s"], filtered_reference[:, k - 1], ftg)[0][fkeep] for k in (1, 2, 3)}
        matched_filter_evidence.add(
            wav.stem, tier, matched_reference, {"filtered": filtered_sampled},
            voiced_mask, cov_formant)
        controls = selection_controls.setdefault(
            tier, {k: formant_evidence.SelectionComparison() for k in (1, 2, 3)})
        for k in (1, 2, 3):
            source_slots = gridalign.sample_onto(
                rf["time_s"], reference_slots[:, k - 1], ftg)[0][fkeep]
            controls[k].add(fsamp["praat"][k][fkeep][voiced_mask],
                            matched_reference[k][voiced_mask],
                            filtered_sampled[k][voiced_mask], source_slots[voiced_mask], k - 1)
        truth_fn = FORMANT_TRUTH.get(wav.stem)
        if truth_fn is not None:
            truth_row = {"stem": wav.stem, "tier": tier}
            for name, cols in (("unfiltered", gf), ("filtered", ff), ("praat_burg", rf)):
                times = cols["time_s"]
                interior = ((times >= TRUTH_MARGIN_S)
                            & (times <= times.max() - TRUTH_MARGIN_S))
                values = np.column_stack([cols[f"f{k}_hz"] for k in range(1, 6)])
                truth = np.array([truth_fn(t) for t in times[interior]])
                truth_row[name] = formant_evidence.score_truth(values[interior], truth)
            track_truth.append(truth_row)
        rmse = {}
        per_file_dev = {}
        for k in (1, 2, 3):
            ref_f = fsamp["praat"][k][fkeep]
            got_f = fsamp["openphon"][k][fkeep]
            both = (ref_f > 0) & (got_f > 0) & voiced_mask
            dev = np.abs(ref_f[both] - got_f[both])
            for t in targets:
                t["formant_dev"][k].extend(dev)
            per_file_dev[f"F{k}"] = [round(float(x), 3) for x in dev]
            rmse[k] = np.sqrt(np.mean(dev**2)) if len(dev) else float("nan")
        for t in targets:
            t["rows"].append(
                (wav.stem, file_agree,
                 np.median(devs) if len(devs) else float("nan"),
                 rmse[1], rmse[2], rmse[3]))

        if args.dump_devs:
            (Path(args.dump_devs) / f"{wav.stem}.json").write_text(json.dumps({
                "stem": wav.stem,
                "tier": tier,
                "unvoiced_cost": params["unvoiced_cost"],
                "operating_point": params,
                "pitch": {"openphon__vs__praat_ac": {
                    "n_frames": len(agree),
                    "n_agree": int(np.sum(agree)),
                    "devs": [round(float(x), 4) for x in devs],
                }},
                "formants": {"openphon__vs__praat_burg": per_file_dev},
            }))

        got_truth = truth_scores(wav.stem, gp["time_s"], gp["f0_hz"])
        ref_truth = truth_scores(wav.stem, rp["time_s"], rp["f0_hz"])
        if got_truth and ref_truth:
            truth_rows.append((wav.stem, *got_truth, *ref_truth))

        # On each tracker's own frames: the truth is a function of time and
        # needs no alignment.
        n_got_cols = sum(1 for k in range(1, 6) if f"f{k}_hz" in gf)
        n_ref_cols = sum(1 for k in range(1, 6) if f"f{k}_hz" in rf)
        ft_got = formant_truth_scores(
            wav.stem, gf["time_s"],
            {k: gf[f"f{k}_hz"] for k in range(1, n_got_cols + 1)}, n_got_cols)
        ft_ref = formant_truth_scores(
            wav.stem, rf["time_s"],
            {k: rf[f"f{k}_hz"] for k in range(1, n_ref_cols + 1)}, n_ref_cols)
        if ft_got and ft_ref:
            formant_truth_rows.append(
                {"stem": wav.stem, "tier": tier,
                 "openphon": ft_got, "praat_burg": ft_ref})

    def print_rows(rows):
        print(f"{'file':<28}{'voice%':>8}{'medF0':>8}{'F1rmse':>9}{'F2rmse':>9}{'F3rmse':>9}")
        for name, va, md, r1, r2, r3 in rows:
            print(f"{name:<28}{va:>8.1f}{md:>8.2f}{r1:>9.1f}{r2:>9.1f}{r3:>9.1f}")

    print_rows(acc["synth"]["rows"])
    if acc["public"]["rows"]:
        print("\npublic real-speech tier (redistributable corpora, gated):")
        print_rows(acc["public"]["rows"])
    if acc["real"]["rows"]:
        print("\nsecondary spontaneous tier (local-only, reported not gated):")
        print_rows(acc["real"]["rows"])
    if acc["stress"]["rows"]:
        print("\nstress set (diagnostic, not gated):")
        print_rows(acc["stress"]["rows"])

    if truth_rows:
        print("\nvs ground truth (diagnostic, not gated; voiced recall % / "
              "median |dF0| Hz / gross-error %):")
        print(f"{'file':<28}{'openphon':>24}{'praat':>24}")
        for name, gr, gm, gg, rr, rm, rg in truth_rows:
            print(f"{name:<28}{gr:>10.1f}{gm:>8.2f}{gg:>6.1f}"
                  f"{rr:>10.1f}{rm:>8.2f}{rg:>6.1f}")

    formant_truth_pooled = {}
    if formant_truth_rows:
        print("\nformants vs the known synthesis poles, median |err| Hz "
              "(labelled column / after monotone pole assignment):")
        print(f"{'file':<26}{'':>3}{'openphon':>22}{'praat burg':>22}"
              f"{'shift%':>16}")
        for row in formant_truth_rows:
            for k in ("F1", "F2", "F3", "F4"):
                g = row["openphon"]["labelled"].get(k)
                r = row["praat_burg"]["labelled"].get(k)
                if not g or not r:
                    continue
                ga = row["openphon"]["assigned"].get(k, {})
                ra = row["praat_burg"]["assigned"].get(k, {})
                shift = (f"{row['openphon']['pct_label_shift']:.0f}/"
                         f"{row['praat_burg']['pct_label_shift']:.0f}"
                         if k == "F1" else "")
                print(f"{row['stem']:<26}{k:>3}"
                      f"{g['median_abs_err_hz']:>13.1f} /"
                      f"{ga.get('median_abs_err_hz', float('nan')):>7.1f}"
                      f"{r['median_abs_err_hz']:>13.1f} /"
                      f"{ra.get('median_abs_err_hz', float('nan')):>7.1f}"
                      f"{shift:>16}")

        def _pool(who, scoring, k):
            rows = [r[who][scoring][k] for r in formant_truth_rows
                    if k in r[who][scoring]]
            n = sum(r["n"] for r in rows)
            if not n:
                return None
            # The RMSE pools exactly. The median does not: this is the weighted
            # mean of the medians by file.
            rmse = math.sqrt(sum(r["rmse_hz"] ** 2 * r["n"] for r in rows) / n)
            return {"n": n, "rmse_hz": rmse,
                    "mean_of_file_median_abs_err_hz":
                        sum(r["median_abs_err_hz"] * r["n"] for r in rows) / n,
                    "mean_of_file_median_signed_err_hz":
                        sum(r["median_signed_err_hz"] * r["n"] for r in rows) / n}

        print(f"\n{'pooled over the synthetic tier':<34}"
              f"{'n':>8}{'RMSE':>9}{'mean med':>10}{'bias':>9}")
        for who in ("openphon", "praat_burg"):
            for scoring in ("labelled", "assigned"):
                for k in ("F1", "F2", "F3", "F4"):
                    p = _pool(who, scoring, k)
                    if not p:
                        continue
                    formant_truth_pooled[f"{who}.{scoring}.{k}"] = p
                    print(f"{who + ' ' + scoring + ' ' + k:<34}{p['n']:>8}"
                          f"{p['rmse_hz']:>9.1f}"
                          f"{p['mean_of_file_median_abs_err_hz']:>10.1f}"
                          f"{p['mean_of_file_median_signed_err_hz']:>+9.1f}")
        shifts = [r["openphon"]["pct_label_shift"] for r in formant_truth_rows]
        shifts_p = [r["praat_burg"]["pct_label_shift"]
                    for r in formant_truth_rows]
        print(f"\nframes whose labels are not the identity assignment: "
              f"openphon {np.mean(shifts):.1f} %, "
              f"Praat burg {np.mean(shifts_p):.1f} % "
              f"(unweighted over {len(shifts)} files)")

    def aggregate(a):
        den = max(a["agree_den"], 1)
        # Raw agreement counts the silence between words, where agreement comes
        # free. The 2x2 table, the rates by class and kappa show the rest.
        tp = a["both_voiced_n"]                       # both call it voiced
        fp = a["openphon_only"]                       # openphon voiced only
        fn = a["praat_only"]                          # Praat voiced only
        tn = a["agree_num"] - tp                      # both call it unvoiced
        po = a["agree_num"] / den
        pe = ((tp + fn) * (tp + fp) + (tn + fp) * (tn + fn)) / (den * den)
        agg = {
            "voicing_agreement_pct": 100.0 * a["agree_num"] / den,
            "openphon_only_pct": 100.0 * a["openphon_only"] / den,
            "praat_only_pct": 100.0 * a["praat_only"] / den,
            "voicing_confusion": {"both_voiced": tp, "both_unvoiced": tn,
                                  "openphon_only": fp, "praat_only": fn},
            "praat_unvoiced_pct": 100.0 * (tn + fp) / den,
            "voiced_recall_pct": 100.0 * tp / max(tp + fn, 1),
            "voiced_precision_pct": 100.0 * tp / max(tp + fp, 1),
            "voicing_kappa": (po - pe) / (1 - pe) if pe < 1 else float("nan"),
            "n_frames": a["agree_den"],
            "n_recordings": len(a["rows"]),
            "f0_median_dev_hz": float(np.median(a["f0_devs"])) if a["f0_devs"] else float("nan"),
        }
        for k in (1, 2, 3):
            d = np.array(a["formant_dev"][k])
            agg[f"f{k}_rmse_hz"] = float(np.sqrt(np.mean(d**2))) if len(d) else float("nan")
            agg[f"f{k}_median_dev_hz"] = float(np.median(d)) if len(d) else float("nan")
            agg[f"f{k}_p75_dev_hz"] = float(np.percentile(d, 75)) if len(d) else float("nan")
            agg[f"f{k}_n"] = int(len(d))
        return agg

    # {tier: set of exempt metric names}; an empty set means the whole tier.
    exempt = {}
    for spec in args.report_only:
        tier_name, _, metric = spec.partition(":")
        if metric:
            exempt.setdefault(tier_name, set()).add(metric)
        else:
            exempt[tier_name] = set()

    def check(label, agg, gates, tier=None):
        print(f"\n{label}:")
        ok = True
        metrics = exempt.get(tier)
        for key, gate in gates.items():
            val = agg[key]
            if key == "voicing_agreement_pct":
                passed, rel = val > gate, ">"
            else:
                passed, rel = val < gate, "<"
            counted = not (metrics == set() or (metrics and key in metrics))
            ok &= bool(passed) or not counted
            note = "" if counted else "  (reported, not gated)"
            print(f"  {key:<26}{val:>9.2f}  (gate {rel} {gate})  "
                  f"{'PASS' if passed else 'FAIL'}{note}")
        return ok

    aggs = {"synth": aggregate(acc["synth"])}
    ok = check("aggregate (synthetic)", aggs["synth"], GATES)
    for tier, label in (("public", "public tier, gated"),
                        ("real", "secondary spontaneous tier")):
        if not acc[tier]["rows"]:
            continue
        agg = aggs[tier] = aggregate(acc[tier])
        whole_tier_exempt = exempt.get(tier) == set()
        ok &= check(f"aggregate ({label})"
                    + (", REPORTED NOT GATED" if whole_tier_exempt else ""),
                    agg, REAL_GATES, tier=tier)
        print("  (RMSE diagnostic, tail = pole-labeling swaps: "
              + "  ".join(f"F{k} {agg[f'f{k}_rmse_hz']:.0f} Hz" for k in (1, 2, 3))
              + ")")
        print(f"  (disagreement direction: openphon-only "
              f"{agg['openphon_only_pct']:.2f}% of frames, Praat-only "
              f"{agg['praat_only_pct']:.2f}%)")
        c = agg["voicing_confusion"]
        print(f"  (voicing 2x2: both-voiced {c['both_voiced']}, "
              f"both-unvoiced {c['both_unvoiced']}, openphon-only "
              f"{c['openphon_only']}, Praat-only {c['praat_only']}; "
              f"Praat calls {agg['praat_unvoiced_pct']:.1f}% of frames "
              f"unvoiced)")
        print(f"  (voiced recall {agg['voiced_recall_pct']:.2f}%, "
              f"precision {agg['voiced_precision_pct']:.2f}%, "
              f"kappa {agg['voicing_kappa']:.4f})")

    # By corpus, diagnostic: the corpora differ in sampling rate, task and
    # recording conditions.
    per_corpus = {k: aggregate(v) for k, v in acc.items() if ":" in k}
    for tier, label in (("public", "public tier"),
                        ("real", "secondary spontaneous tier")):
        rows_c = {k: v for k, v in per_corpus.items() if k.startswith(f"{tier}:")}
        if len(rows_c) < 2:
            continue
        print(f"\n{label} by corpus (diagnostic, not gated):")
        print(f"  {'corpus':<18}{'recs':>6}{'voice%':>9}{'op-only%':>10}"
              f"{'pr-only%':>10}{'medF0':>8}{'medF1':>8}{'medF2':>8}{'medF3':>8}")
        for name, agg in sorted(rows_c.items()):
            print(f"  {name.split(':', 1)[1]:<18}{agg['n_recordings']:>6}"
                  f"{agg['voicing_agreement_pct']:>9.2f}"
                  f"{agg['openphon_only_pct']:>10.2f}{agg['praat_only_pct']:>10.2f}"
                  f"{agg['f0_median_dev_hz']:>8.2f}"
                  + "".join(f"{agg[f'f{k}_median_dev_hz']:>8.1f}" for k in (1, 2, 3)))
    aggs.update(per_corpus)

    track_report = track_evidence.report(GATES, REAL_GATES)
    track_report["ground_truth_per_file"] = track_truth
    track_report["truth_margin_s"] = TRUTH_MARGIN_S
    print("\nFormant tracks, unfiltered (gated above) and filtered (diagnostic), "
          "against the same targets:")
    for diagnostic in track_report["same_target_diagnostics"]:
        print(f"  {diagnostic['tier']} {diagnostic['track']} {diagnostic['slot']} "
              f"{diagnostic['metric']}={diagnostic['value']} "
              f"< {diagnostic['threshold']}: "
              f"{'PASS' if diagnostic['passed'] else 'FAIL'}")
    matched_report = matched_filter_evidence.report(GATES, REAL_GATES)
    matched_report["common_support_control"] = {
        tier: {f"F{k}": control.result() for k, control in controls.items()}
        for tier, controls in selection_controls.items()}
    matched_report["reference_policy"] = (
        "Praat Burg candidates filtered at bandwidth <= 400 Hz before alignment, "
        "then sorted/compacted exactly as openphon's optional filter does. "
        "This controls selection-policy mismatch; it is not ground-truth accuracy.")
    matched_report["configurations"] = {"filtered": {"max_bandwidth_hz": MAX_BANDWIDTH_HZ},
                                         "reference": {"max_bandwidth_hz": MAX_BANDWIDTH_HZ}}
    print("\nMatched-filter control: identical 400 Hz selection on both methods")
    for diagnostic in matched_report["same_target_diagnostics"]:
        print(f"  {diagnostic['tier']} {diagnostic['slot']} "
              f"{diagnostic['metric']}={diagnostic['value']} "
              f"< {diagnostic['threshold']}: "
              f"{'PASS' if diagnostic['passed'] else 'FAIL'}")
    print("\nRESULT (gates, unfiltered formants):", "PASS" if ok else "FAIL")

    if args.json_out:
        Path(args.json_out).write_text(json.dumps({
            "split": args.split,
            "unvoiced_cost": params["unvoiced_cost"],
            "operating_point": params,
            "gates": {"synthetic": GATES, "real": REAL_GATES},
            "gated_formant_track": "unfiltered",
            "match_tol_s": MATCH_TOL_S,
            "coverage": coverage,
            "aggregates": aggs,
            "per_file": {
                tier: [dict(zip(
                    ("stem", "voicing_agreement_pct", "f0_median_dev_hz",
                     "f1_rmse_hz", "f2_rmse_hz", "f3_rmse_hz"), r))
                    for r in acc[tier]["rows"]]
                for tier in ("synth", "real", "public", "stress")
                if acc[tier]["rows"]
            },
            "ground_truth": [dict(zip(
                ("stem", "openphon_voiced_recall_pct", "openphon_median_dev_hz",
                 "openphon_gross_err_pct", "praat_voiced_recall_pct",
                 "praat_median_dev_hz", "praat_gross_err_pct"), r))
                for r in truth_rows],
            "formant_ground_truth": {
                "openphon_track": "unfiltered",
                "per_file": formant_truth_rows,
                "pooled": formant_truth_pooled,
                "margin_s": TRUTH_MARGIN_S,
            },
            "formant_tracks": track_report,
            "matched_filter_control": matched_report,
            "passed": bool(ok),
        }, indent=2, default=float))
        print("wrote", args.json_out)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
