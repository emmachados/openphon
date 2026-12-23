"""Voicing decisions of openphon builds and Praat on speakers that no earlier
comparison had used, against closures in an EGG or laryngograph signal.

heldout_voicing.json lists the recordings, with licences and SHA-256, from the
French Lombard Dataset, MOCHA-TIMIT, CMU ARCTIC and the Saarbrücken Voice
Database. They are fetched into CACHE (2.3 GB) and not redistributed. Trackers
are read at the reference frame plus the delay of the sound behind the
closures; --late NAME also reads a build at its analysis time. Errors are
averaged over the speakers of each stratum and then over the strata.

Needs SciPy.

Usage: heldout_voicing.py CACHE --cli NAME=PATH [--cli NAME=PATH ...]
           [--late NAME] [--shift MS] [--out FILE] [--jobs N]
"""
import argparse
import functools
import io
import json
import sys
import tarfile
import tempfile
import wave
import zlib
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import pitch_corpora as pc  # noqa: E402
import reference_position as rp  # noqa: E402

MANIFEST = HERE / "heldout_voicing.json"
VOICED, UNCERTAIN = ((0.3, 0.2, 0.1), 1.5), ((0.05, 0.03), 1.2)
AROUND = 0.3        # s scored before the first and after the last run
LOCAL_HEADER = 512  # bytes read for a zip member's local header
SEED, SAMPLES = 20261223, 10000


# Fetching

def joined(parts, offset, n):
    """n bytes from OFFSET of an archive split into parts, by range requests."""
    out = b""
    for part in parts:
        if offset < part["bytes"] and n:
            take = min(n, part["bytes"] - offset)
            data, _ = pc.get(part["url"], offset, offset + take - 1, pc.ZENODO_PAUSE)
            out += data
            offset, n = 0, n - take
        else:
            offset -= part["bytes"]
    return out


def unpack(data, member):
    """A zip member from its local header on, checked against its CRC-32."""
    _, method, compressed, size, crc = member
    start = 30 + int.from_bytes(data[26:28], "little") + int.from_bytes(data[28:30], "little")
    data = data[start:start + compressed]
    out = zlib.decompress(data, -15) if method == 8 else data
    if len(out) != size or f"{zlib.crc32(out):08x}" != crc:
        raise ValueError("CRC-32 or size differs from heldout_voicing.json")
    return out


def fetch_member(path, parts, member):
    if path.exists() and path.stat().st_size == member[3] and f"{pc.crc32(path):08x}" == member[4]:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    whole = sum(p["bytes"] for p in parts)
    path.write_bytes(unpack(joined(parts, member[0], min(member[2] + LOCAL_HEADER, whole - member[0])), member))


def fetch_mocha(root, archives, wanted):
    """The .wav and .lar files of the wanted ids, from the speakers' archives."""
    root.mkdir(parents=True, exist_ok=True)
    for speaker, a in archives.items():
        names = {f"{i}.{kind}" for i in wanted if i.split("_")[0] == speaker for kind in ("wav", "lar")}
        if all((root / n).exists() for n in names):
            continue
        archive = root / a["url"].rsplit("/", 1)[1]
        if not archive.exists():
            pc.download(a["url"], archive)
        if pc.sha256(archive) != a["sha256"]:
            raise ValueError(f"{archive.name}: SHA-256 differs from heldout_voicing.json")
        with tarfile.open(archive) as t:
            for m in t.getmembers():
                name = m.name.rsplit("/", 1)[-1]
                if m.isfile() and name in names:
                    (root / name).write_bytes(t.extractfile(m).read())


def fetch(cache, manifest):
    """Every recording, as (speech, EGG) paths by (corpus, id)."""
    root, corpora, out = Path(cache) / "heldout_voicing", manifest["corpora"], {}
    by = {c: [r for r in manifest["recordings"] if r["corpus"] == c] for c in corpora}
    for r in by["flombard"] + by["arctic"]:
        c = corpora[r["corpus"]]
        path = root / r["corpus"] / f"{r['id']}.wav"
        fetch_member(path, c["parts"] if "parts" in c else [c["archives"][r["speaker"]]], r["member"])
        out[r["corpus"], r["id"]] = path, path
    fetch_mocha(root / "mocha", corpora["mocha"]["archives"], [r["id"] for r in by["mocha"]])
    for r in by["mocha"]:
        out["mocha", r["id"]] = root / "mocha" / f"{r['id']}.wav", root / "mocha" / f"{r['id']}.lar"
    for pair, speech, egg in pc.fetch_heldout(cache, pc.heldout_selection()):
        if pair["kind"] == "sentence":
            out["svd", str(pair["session"])] = speech, egg
    return out


def sphere(data):
    """Samples and rate of a NIST SPHERE file with 16-bit PCM."""
    n = int(data[8:16])
    fields = dict(line.split(None, 2)[::2] for line in data[:n].decode("latin-1").splitlines()
                  if line.count(" -") == 1 and len(line.split(None, 2)) == 3)
    order = "<i2" if fields["sample_byte_format"].strip() == "01" else ">i2"
    return np.frombuffer(data[n:n + (len(data) - n) // 2 * 2], order), int(fields["sample_rate"])


def load(corpus, speech, egg):
    """Speech and EGG as 16-bit samples of equal length, and their rate."""
    if corpus == "mocha":
        (x, sr), (e, egg_sr) = sphere(speech.read_bytes()), sphere(egg.read_bytes())
    elif corpus == "svd":
        from egg_corpora import read_nsp
        (x, sr), (e, egg_sr) = read_nsp(speech), read_nsp(egg)
        x, e = (np.round(v * 32768).clip(-32768, 32767) for v in (x, e))
    else:
        with wave.open(io.BytesIO(speech.read_bytes())) as w:
            both = np.frombuffer(w.readframes(w.getnframes()), "<i2").reshape(-1, w.getnchannels())
            sr = egg_sr = w.getframerate()
        x, e = both[:, 0], both[:, 1]
    if sr != egg_sr:
        raise ValueError(f"{speech}: the rates of speech and EGG differ")
    n = min(len(x), len(e))
    return x[:n].astype("<i2"), e[:n].astype("<i2"), sr


def prepared(rec, paths, tmp):
    """The mono speech file of a recording, and its EGG and rate, checked."""
    x, e, sr = load(rec["corpus"], *paths)
    speech, egg = Path(tmp) / "speech.wav", Path(tmp) / "egg.wav"
    pc.write_wav(speech, x, sr)
    pc.write_wav(egg, e, sr)
    if (pc.sha256(speech), pc.sha256(egg)) != (rec["sha256"], rec["egg_sha256"]):
        raise ValueError(f"{rec['corpus']} {rec['id']}: SHA-256 differs from heldout_voicing.json")
    return speech, e.astype(float) / 32768, sr


# Reference

class Closures:
    """Voicing and F0 from the closures of an EGG channel.

    A frame in a run of closures above VOICED is voiced; one only in a run
    above UNCERTAIN is left out. Several thresholds, because a low one admits
    the opening peak, which breaks a run."""

    def __init__(self, egg, sr):
        d = rp.derivative(egg, sr)
        self.height, self.noise = rp.levels(d, sr)

        def found(levels, over_noise):
            return [r for c in levels for r in rp.runs_above(d, sr, max(c * self.height, over_noise * self.noise))]

        self.voiced = found(*VOICED)
        self.any = self.voiced + found(*UNCERTAIN)
        self.runs = rp.closure_runs(egg, sr)

    def code(self, t):
        inside = [np.any([(t >= r[0]) & (t <= r[-1]) for r in runs], axis=0) if runs else np.zeros(len(t), bool)
                  for runs in (self.voiced, self.any)]
        return np.where(inside[0], "V", np.where(inside[1], "X", "U"))

    def quality(self, seconds):
        change = [np.abs(np.log2(np.diff(r)[1:] / np.diff(r)[:-1])) for r in self.runs]
        return {"closures": int(sum(len(r) for r in self.runs)), "noise": float(self.noise / self.height),
                "irregular": float(np.mean(np.concatenate(change) > np.log2(1.25))) if change else 1.0,
                "uncertain": float(np.mean(self.code(np.arange(0.02, seconds - 0.02, 0.01)) == "X"))}


def usable(q):
    return q["closures"] >= 30 and q["noise"] <= 0.15 and q["irregular"] <= 0.15 and q["uncertain"] <= 0.10


def group(rec):
    """Whose delay a recording takes."""
    return rec["corpus"], rec["sex"] if rec["corpus"] == "svd" else rec["speaker"]


def measure(job):
    rec, paths = job
    with tempfile.TemporaryDirectory(prefix="openphon_heldout_") as tmp:
        wav, egg, sr = prepared(rec, paths, tmp)
        speech, _ = pc.read_wav(wav)
    c = Closures(egg, sr)
    z, periods = rp.energy_phases(c.runs, speech, sr)
    return {"z": complex(z.sum()), "f0": float(1 / np.median(np.concatenate([np.diff(r) for r in c.runs]))),
            "quality": c.quality(len(egg) / sr)}


def delays(recordings, measured):
    """{group: (delay in s, median F0)}: the mean phase of the speech energy
    after a closure, as a time of the median period."""
    out = {}
    for g in dict.fromkeys(map(group, recordings)):
        own = [m for r, m in zip(recordings, measured) if group(r) == g]
        f0 = float(np.median([m["f0"] for m in own]))
        out[g] = float(np.angle(sum(m["z"] for m in own)) / (2 * np.pi) / f0), f0
    return out


# Scoring

def lateness(f0):
    """How late, in s, builds up to rc.5 print a frame of a voice at f0."""
    return (1 / pc.FLOOR - 1 / f0) / 2


def counts(code, f_ref, values):
    """[misses, false alarms, scored, gross, voiced in both] on given frames."""
    ref, tool = code == "V", values > 0
    both = ref & tool & (f_ref > 0)
    return [int((ref & ~tool).sum()), int((~ref & tool).sum()), len(code),
            int((np.abs(values[both] / f_ref[both] - 1) > 0.2).sum()), int(both.sum())]


def score(job):
    rec, paths, binaries, late, (delay, f0), shift = job
    with tempfile.TemporaryDirectory(prefix="openphon_heldout_") as tmp:
        wav, egg, sr = prepared(rec, paths, tmp)
        c = Closures(egg, sr)
        t = np.arange(0.03, len(egg) / sr - 0.03, pc.STEP)
        values = pc.tracks_at(binaries, wav, t + delay + shift)
        for name in late:
            samples = np.round(pc.read_wav(wav)[0] * 32768).astype("<i2")
            values[f"{name}_true_time"] = pc.track_at(functools.partial(pc.cli_pitch, binaries[name]), samples, sr,
                                                      t + delay + shift + lateness(f0), Path(tmp) / "cut.wav")
    code = c.code(t)
    keep = np.logical_and.reduce([np.isfinite(v) for v in values.values()]) & (code != "X")
    keep &= (t >= min(r[0] for r in c.any) - AROUND) & (t <= max(r[-1] for r in c.any) + AROUND)
    f_ref = rp.period_f0(c.runs, t)
    return {name: counts(code[keep], f_ref[keep], v[keep]) for name, v in values.items()}


def speaker_rates(recordings, scores, tool, corpora):
    """{(corpus, speaker): (voicing error, gross F0 error)} in per cent."""
    total = {}
    for r, s in zip(recordings, scores):
        if r["corpus"] in corpora:
            key = r["corpus"], r["speaker"]
            total[key] = np.add(total.get(key, np.zeros(5)), s[tool])
    return {k: (100 * (n[0] + n[1]) / n[2], 100 * n[3] / n[4] if n[4] else np.nan) for k, n in total.items()}


def compare(rates, strata, pairs, samples=SAMPLES):
    """Differences by stratum and their mean, with one-sided 95 % bounds."""
    rng = np.random.default_rng(SEED)
    draws = {s: rng.integers(0, len(rates[s][pairs[0][0]]), (samples, len(rates[s][pairs[0][0]]))) for s in strata}
    out = {}
    for x, y in pairs:
        for k, measure_name in enumerate(("voicing_error", "gross_f0_error")):
            rows, means, boots = {}, [], []
            for s in strata:
                d = np.array([a[k] - b[k] for a, b in zip(rates[s][x].values(), rates[s][y].values())])
                means.append(np.nanmean(d))
                boots.append(np.nanmean(d[draws[s]], axis=1))
                rows[s] = [means[-1], *np.percentile(boots[-1], [5, 95])]
            rows["mean"] = [np.mean(means), *np.percentile(np.mean(boots, axis=0), [5, 95])]
            out.setdefault(f"{x} - {y}", {})[measure_name] = {
                s: dict(zip(("points", "lower_95", "upper_95"), map(float, v))) for s, v in rows.items()}
    return out


def pooled(recordings, scores, tools):
    """Errors over all frames of each corpus and sex."""
    out = {}
    for corpus in dict.fromkeys(r["corpus"] for r in recordings):
        for sex in ("female", "male", "all"):
            rows = [(r, s) for r, s in zip(recordings, scores) if r["corpus"] == corpus and sex in (r["sex"], "all")]
            n = {t: np.sum([s[t] for _, s in rows], axis=0) for t in tools}
            out.setdefault(corpus, {})[sex] = {
                "speakers": len({r["speaker"] for r, _ in rows}), "recordings": len(rows), "frames": int(n[tools[0]][2]),
                **{t: {"voicing_error_pct": 100 * float(v[0] + v[1]) / float(v[2]),
                       "gross_f0_error_pct": 100 * float(v[3]) / float(v[4])} for t, v in n.items()}}
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("cache", type=Path)
    ap.add_argument("--cli", action="append", required=True, help="NAME=path of an openphon CLI build")
    ap.add_argument("--late", action="append", default=[], help="a build up to rc.5, read at its analysis time too")
    ap.add_argument("--shift", type=float, default=0.0, help="ms added to every delay")
    ap.add_argument("--out", default="heldout_voicing_report.json")
    ap.add_argument("--jobs", type=int)
    args = ap.parse_args()
    binaries = pc.builds(args.cli)
    if set(args.late) - set(binaries):
        ap.error("--late must name a build given with --cli")
    sources = pc.validation_sources("heldout_voicing.py", "heldout_voicing.json", "reference_position.py",
                                    "egg_corpora.py", "egg_octave_heldout.json")
    before = {p: pc.sha256(p) for p in sources}
    manifest = json.loads(MANIFEST.read_text())
    recordings = manifest["recordings"]
    paths = fetch(args.cache, manifest)
    paths = [paths[r["corpus"], r["id"]] for r in recordings]
    with ProcessPoolExecutor(args.jobs) as ex:
        measured = list(ex.map(measure, zip(recordings, paths), chunksize=4))
        out = [f"{r['corpus']} {r['id']}" for r, m in zip(recordings, measured) if not usable(m["quality"])]
        if out:
            raise ValueError(f"Recordings that do not meet the rule for the EGG: {out}")
        delay = delays(recordings, measured)
        scores = list(ex.map(score, [(r, p, binaries, args.late, delay[group(r)], args.shift / 1000)
                                     for r, p in zip(recordings, paths)], chunksize=4))
    tools = list(scores[0])
    builds = [t for b in binaries for t in (b, f"{b}_true_time") if t in tools]
    strata = {}
    for c, d in manifest["corpora"].items():
        strata.setdefault(d["stratum"], []).append(c)
    rates = {s: {t: speaker_rates(recordings, scores, t, cs) for t in tools} for s, cs in strata.items()}
    pairs = [(b, a) for i, b in enumerate(builds) for a in builds[:i]] + [(b, "Praat") for b in builds]
    means = {t: {"voicing_error_pct": {}, "gross_f0_error_pct": {}} for t in tools}
    for t in tools:
        for k, name in enumerate(means[t]):
            by = {s: float(np.nanmean([v[k] for v in rates[s][t].values()])) for s in strata}
            means[t][name] = {**by, "mean": float(np.mean(list(by.values())))}
    pc.check_sources(before)
    pc.write_report(args.out, {
        **pc.header(binaries, sources), "shift_ms": args.shift,
        "corpora": {c: {k: d[k] for k in ("corpus", "url", "licence", "check", "stratum")}
                    for c, d in manifest["corpora"].items()},
        "delays_ms": {f"{c} {g}": {"delay": 1000 * d, "median_f0_hz": f0} for (c, g), (d, f0) in delay.items()},
        "speaker_means": means, "differences": compare(rates, strata, pairs), "pooled": pooled(recordings, scores, tools),
        "per_recording": [{**{k: r[k] for k in ("corpus", "id", "speaker", "sex")}, **m["quality"],
                           "counts": s} for r, m, s in zip(recordings, measured, scores)]})
    report = json.loads(Path(args.out).read_text())
    speakers = len({(r["corpus"], r["speaker"]) for r in recordings})
    print(f"{speakers} speakers, {len(recordings)} recordings. Means over speakers, then strata")
    for t in tools:
        v, g = means[t]["voicing_error_pct"], means[t]["gross_f0_error_pct"]
        print(f"  {t:20s} voicing error " + ", ".join(f"{s} {x:.2f}" for s, x in v.items())
              + " %; gross F0 error " + ", ".join(f"{x:.2f}" for x in g.values()) + " %")
    for pair, d in report["differences"].items():
        for name, rows in d.items():
            print(f"  {pair}, {name}: " + ", ".join(
                f"{s} {r['points']:+.2f} [{r['lower_95']:+.2f}, {r['upper_95']:+.2f}]" for s, r in rows.items()))
    print(f"Report: {args.out}")


if __name__ == "__main__":
    main()
