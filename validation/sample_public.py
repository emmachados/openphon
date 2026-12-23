"""Select the public real-speech tier from redistributable corpora.

ciempiess_hf (CIEMPIESS Light, CC BY-SA 4.0) and common_voice_hf (Common Voice
17.0 Spanish, CC0) come from pinned revisions on the Hugging Face hub;
common_voice and ciempiess read local copies. Speakers are ranked by a hash
within gender, so a corpus release always gives the same clips. Decoders can
differ between platforms: fetch_public.py downloads the release benchmark.

Usage:
  python sample_public.py --source ciempiess_hf --speakers 20 --per-speaker 12
  python sample_public.py --source common_voice --root CORPUS \\
      --tsv test.tsv --speakers 20 --per-speaker 3 --append
  python sample_public.py --from-manifest wavs/public/manifest.csv
"""

import argparse
import csv
import datetime as _dt
import hashlib
import json
import shutil
import subprocess
import sys
import tarfile
import time
import urllib.error
import urllib.parse
import urllib.request
import wave
from collections import defaultdict
from pathlib import Path

from audio_identity import matches_manifest, pcm_sha256

HERE = Path(__file__).parent
DEST = HERE / "wavs" / "public"

TARGET_RATE = 16000

# Both corpora at 16 kHz, which leaves them the same bandwidth, well above the
# 5500 Hz formant ceiling.

HF_API = "https://datasets-server.huggingface.co"
HF_FILES = "https://huggingface.co/datasets"
CIEMPIESS_DATASET = "ciempiess/ciempiess_light"
CIEMPIESS_CONFIG = "ciempiess_light"
CIEMPIESS_SPLIT = "train"
CIEMPIESS_REVISION = "3d6afb2b3b8dd00ad8f5b1288fe4c18f5882faaa"
# Git LFS object hashes published by the corpus author at the pinned revision.
CIEMPIESS_SHARDS = [
    "bb6bbdd1755bba0994016d608feb82e25f3f03659754f771aed75bad529d45f7",
    "996b4e3a8fdd64c04c51b39336bb0e32fa884f3cbc264b4d3e632446e97ceeb5",
    "722097e1eb9fa1b3699a1f15bea27cd7f56a3e5730bacd0c33a0426a26c25677",
    "e72cc33b7f45d87aa252c6bd207a63e3769373ba05e80983833c5eb15c460f53",
]

# The rows API does not serve this dataset. The split is a transcript (5 MB)
# and a tarball of MP3s (750 MB), both cached.
CV_DATASET = "fsicoli/common_voice_17_0"
CV_REVISION = "8262c16bf297c87a9cd88c51997c4758ed7a8ba2"
CV_SPLIT = "test"
CV_LOCALE = "es"
CACHE = HERE / ".corpus_cache"

MANIFEST_FIELDS = [
    "stem", "speaker", "gender", "corpus", "corpus_version", "licence",
    "source_id", "sample_rate", "duration_s", "sha256", "transcript", "pcm_sha256",
]

# Both corpora have a transcript for every clip, kept in the manifest.


def _rank(key):
    return hashlib.blake2b(str(key).encode("utf-8"), digest_size=8).hexdigest()


def have_ffmpeg():
    return shutil.which("ffmpeg") is not None


def to_wav(src, dest, rate=TARGET_RATE):
    """Decode/resample to mono 16-bit PCM WAV."""
    subprocess.run(
        ["ffmpeg", "-y", "-loglevel", "error", "-i", str(src),
         "-ac", "1", "-ar", str(rate), "-sample_fmt", "s16", str(dest)],
        check=True,
    )


def wav_duration(path):
    with wave.open(str(path)) as w:
        return w.getnframes() / float(w.getframerate())


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


# The rows API returns transient 5xx under load. A 404 or a 401 fails at once:
# the corpus has moved.
_RETRY_STATUS = {408, 425, 429, 500, 502, 503, 504}
# Failures come in bursts: enough retries for a few minutes.
_RETRIES = 8
_MAX_DELAY = 60.0


def _with_retry(fn, what):
    delay = 2.0
    for attempt in range(1, _RETRIES + 1):
        try:
            return fn()
        except urllib.error.HTTPError as exc:
            if exc.code not in _RETRY_STATUS or attempt == _RETRIES:
                raise
            reason = f"HTTP {exc.code}"
        except (urllib.error.URLError, TimeoutError, ConnectionError) as exc:
            if attempt == _RETRIES:
                raise
            reason = f"{type(exc).__name__}: {getattr(exc, 'reason', str(exc))}"
        print(f"    {what}: {reason}, retrying in {delay:.0f}s "
              f"({attempt}/{_RETRIES - 1})", file=sys.stderr, flush=True)
        time.sleep(delay)
        delay = min(delay * 2, _MAX_DELAY)


def _get_json(url, params=None, timeout=120):
    if params:
        url = f"{url}?{urllib.parse.urlencode(params)}"

    def once():
        with urllib.request.urlopen(url, timeout=timeout) as r:
            return json.loads(r.read().decode("utf-8"))

    return _with_retry(once, url.split("?")[0].rsplit("/", 1)[-1])


def _download(url, dest, timeout=180):
    def once():
        with urllib.request.urlopen(url, timeout=timeout) as r, \
                open(dest, "wb") as f:
            shutil.copyfileobj(r, f)

    return _with_retry(once, "download")


# CIEMPIESS over HF

def _ciempiess_revision(asset_url):
    """The dataset revision, a path segment of the signed asset URL."""
    for part in urllib.parse.urlparse(asset_url).path.split("/"):
        if len(part) == 40 and all(c in "0123456789abcdef" for c in part):
            return part
    return None


def _ciempiess_rows_for(speaker, limit):
    d = _get_json(f"{HF_API}/filter", {
        "dataset": CIEMPIESS_DATASET, "config": CIEMPIESS_CONFIG,
        "split": CIEMPIESS_SPLIT, "where": f"\"speaker_id\"='{speaker}'",
        "offset": 0, "length": min(limit, 100),
    })
    return [r["row"] for r in d.get("rows", [])]


def collect_ciempiess_hf(args):
    """Pick clips from CIEMPIESS Light on the hub.

    Speakers are ranked by hash within each gender and taken alternately. The
    pool comes from `/statistics`, without downloading the corpus.
    """
    stats = _get_json(f"{HF_API}/statistics", {
        "dataset": CIEMPIESS_DATASET, "config": CIEMPIESS_CONFIG,
        "split": CIEMPIESS_SPLIT,
    })
    counts = {}
    for col in stats.get("statistics", []):
        if col["column_name"] == "speaker_id":
            counts = col["column_statistics"]["frequencies"]
    if not counts:
        sys.exit("could not enumerate CIEMPIESS speakers from the hub")

    eligible = [s for s, n in counts.items() if n >= args.per_speaker]
    # Speaker ids begin with the gender, F_ or M_.
    by_gender = defaultdict(list)
    for s in eligible:
        by_gender["female" if s.startswith("F") else "male"].append(s)
    for g in by_gender:
        by_gender[g].sort(key=_rank)

    chosen = []
    while len(chosen) < args.speakers and any(by_gender.values()):
        for g in ("female", "male"):
            if by_gender[g] and len(chosen) < args.speakers:
                chosen.append((by_gender[g].pop(0), g))
    print(f"{len(eligible)} eligible speakers, taking {len(chosen)} "
          f"({sum(1 for _, g in chosen if g == 'female')} female)")

    picks = []
    for i, (spk, gender) in enumerate(chosen, start=1):
        rows = _ciempiess_rows_for(spk, max(args.per_speaker * 2, 20))
        rows.sort(key=lambda r: _rank(r["audio_id"]))
        for j, row in enumerate(rows[:args.per_speaker], start=1):
            picks.append({
                "stem": f"cp{i:02d}_{j:02d}",
                "url": row["audio"][0]["src"],
                "speaker": spk,
                "gender": gender,
                "corpus": "ciempiess_light",
                "corpus_version": None,   # filled from the revision below
                "licence": "CC-BY-SA-4.0",
                "source_id": row["audio_id"],
                "transcript": (row.get("normalized_text") or "").strip(),
            })
        print(f"  {spk}: {min(len(rows), args.per_speaker)} clips", flush=True)
    if picks:
        rev = _ciempiess_revision(picks[0]["url"])
        for p in picks:
            p["corpus_version"] = rev
    return picks


# Common Voice

def collect_common_voice(args):
    """Pick clips from a Common Voice transcript TSV, grouped by client_id.

    The provenance records the TSV, `validated.tsv` by default, because the
    selection depends on it.
    """
    root = Path(args.root)
    tsv = root / args.tsv
    clips = root / "clips"
    if not tsv.exists():
        sys.exit(f"expected {tsv}; point --root at an extracted Common Voice "
                 f"language directory containing {args.tsv} and clips/")

    by_speaker = defaultdict(list)
    with open(tsv, encoding="utf-8", newline="") as f:
        for row in csv.DictReader(f, delimiter="\t"):
            cid, path = row.get("client_id"), row.get("path")
            if cid and path:
                by_speaker[cid].append(row)

    eligible = [s for s, rows in by_speaker.items() if len(rows) >= args.per_speaker]
    # Stratify on the self-reported gender where a speaker's clips agree; pool
    # the rest.
    def gender_of(rows):
        vals = {(r.get("gender") or "").strip().lower() for r in rows}
        vals.discard("")
        for g in ("female_feminine", "female"):
            if g in vals:
                return "female"
        for g in ("male_masculine", "male"):
            if g in vals:
                return "male"
        return "unknown"

    by_gender = defaultdict(list)
    for s in eligible:
        by_gender[gender_of(by_speaker[s])].append(s)
    for g in by_gender:
        by_gender[g].sort(key=_rank)

    chosen = []
    order = [g for g in ("female", "male", "unknown") if by_gender[g]]
    while len(chosen) < args.speakers and any(by_gender[g] for g in order):
        for g in order:
            if by_gender[g] and len(chosen) < args.speakers:
                chosen.append((by_gender[g].pop(0), g))
    print(f"{len(eligible)} eligible speakers in {args.tsv}, taking "
          f"{len(chosen)} ({sum(1 for _, g in chosen if g == 'female')} female, "
          f"{sum(1 for _, g in chosen if g == 'unknown')} unreported)")

    picks = []
    for i, (spk, gender) in enumerate(chosen, start=1):
        rows = sorted(by_speaker[spk], key=lambda r: _rank(r["path"]))
        for j, row in enumerate(rows[:args.per_speaker], start=1):
            picks.append({
                "stem": f"cv{i:02d}_{j:02d}",
                "src": clips / row["path"],
                "speaker": spk[:16],
                "gender": gender,
                "corpus": "common_voice_es",
                "corpus_version": args.corpus_version,
                "licence": "CC0-1.0",
                "source_id": row["path"],
                "transcript": (row.get("sentence") or "").strip(),
            })
    return picks


# Common Voice over HF

def _cv_cache_files():
    """Fetch the pinned transcript and audio tarball (750 MB) if absent."""
    CACHE.mkdir(parents=True, exist_ok=True)
    base = f"{HF_FILES}/{CV_DATASET}/resolve/{CV_REVISION}/"
    tsv = CACHE / f"cv17_{CV_LOCALE}_{CV_SPLIT}.tsv"
    tar = CACHE / f"cv17_{CV_LOCALE}_{CV_SPLIT}_0.tar"
    for remote, dest in (
        (f"transcript/{CV_LOCALE}/{CV_SPLIT}.tsv", tsv),
        (f"audio/{CV_LOCALE}/{CV_SPLIT}/{CV_LOCALE}_{CV_SPLIT}_0.tar", tar),
    ):
        if dest.exists():
            continue
        print(f"  fetching {remote} -> {dest.name}", flush=True)
        with urllib.request.urlopen(base + remote, timeout=1800) as r, \
                open(dest, "wb") as f:
            shutil.copyfileobj(r, f, 1024 * 1024)
    return tsv, tar


def collect_common_voice_hf(args):
    """Like `common_voice`, from the files of a public mirror."""
    tsv, tar = _cv_cache_files()
    member_prefix = f"{CV_LOCALE}_{CV_SPLIT}_0/"

    class _Shim:
        pass

    shim = _Shim()
    shim.__dict__.update(vars(args))
    shim.root = str(tsv.parent)
    shim.tsv = tsv.name
    shim.corpus_version = (f"hf:{CV_DATASET}@{CV_REVISION} "
                           f"({CV_LOCALE} {CV_SPLIT} split)")
    picks = collect_common_voice(shim)
    for p in picks:
        p["tar"] = tar
        p["tar_member"] = member_prefix + p["source_id"]
        p.pop("src", None)
    return picks


# Local CIEMPIESS-like tree

def collect_ciempiess(args):
    """Pick wavs from a CIEMPIESS-style tree (speaker directories of wavs)."""
    root = Path(args.root)
    wavs = sorted(root.rglob("*.wav"))
    if not wavs:
        sys.exit(f"no .wav under {root}")
    by_speaker = defaultdict(list)
    for w in wavs:
        by_speaker[w.parent.name].append(w)

    eligible = [s for s, ws in by_speaker.items() if len(ws) >= args.per_speaker]
    eligible.sort(key=_rank)
    picks = []
    for i, spk in enumerate(eligible[:args.speakers], start=1):
        for j, w in enumerate(sorted(by_speaker[spk], key=_rank)[:args.per_speaker],
                              start=1):
            picks.append({
                "stem": f"cp{i:02d}_{j:02d}",
                "src": w,
                "speaker": spk,
                "gender": "unknown",
                "corpus": "ciempiess",
                "corpus_version": args.corpus_version,
                "licence": "CC-BY-SA-4.0",
                "source_id": w.name,
            })
    return picks


COLLECTORS = {
    "ciempiess_hf": collect_ciempiess_hf,
    "common_voice": collect_common_voice,
    "common_voice_hf": collect_common_voice_hf,
    "ciempiess": collect_ciempiess,
}

# Sources that need only a network connection. The gated tier uses no other.
HUB_SOURCES = {"ciempiess_hf", "common_voice_hf"}


# Materialise

def _extract_member(tar_path, member, dest, handles={}):
    """Pull one member out of a cached tarball, whose handle stays open."""
    t = handles.get(str(tar_path))
    if t is None:
        t = handles[str(tar_path)] = tarfile.open(tar_path)
    src = t.extractfile(member)
    if src is None:
        raise KeyError(member)
    with open(dest, "wb") as f:
        shutil.copyfileobj(src, f)


def materialise(picks, dest, rate, work):
    """Fetch/decode each pick into dest, returning manifest rows."""
    rows = []
    for n, p in enumerate(picks, start=1):
        out = dest / f"{p['stem']}.wav"
        try:
            if "url" in p:
                tmp = work / f"{p['stem']}.src"
                _download(p["url"], tmp)
                to_wav(tmp, out, rate)
                tmp.unlink(missing_ok=True)
            elif "tar_member" in p:
                tmp = work / f"{p['stem']}.src"
                _extract_member(p["tar"], p["tar_member"], tmp)
                to_wav(tmp, out, rate)
                tmp.unlink(missing_ok=True)
            else:
                to_wav(p["src"], out, rate)
        except Exception as exc:                      # noqa: BLE001
            print(f"  fetch/decode failed, skipping {p['source_id']}: {exc}",
                  file=sys.stderr)
            continue
        rows.append({
            "stem": p["stem"],
            "speaker": p["speaker"],
            "gender": p["gender"],
            "corpus": p["corpus"],
            "corpus_version": p["corpus_version"] or "",
            "licence": p["licence"],
            "source_id": p["source_id"],
            "sample_rate": rate,
            "duration_s": round(wav_duration(out), 2),
            "sha256": sha256(out),
            "pcm_sha256": pcm_sha256(out),
            "transcript": p.get("transcript", ""),
        })
        if n % 25 == 0 or n == len(picks):
            print(f"  {n}/{len(picks)} clips", flush=True)
    return rows


def _ciempiess_manifest_audio(wanted, dest, work):
    """Read the shards that the author published, without the filter API."""
    import pyarrow.parquet as parquet

    if any(row["corpus_version"] != CIEMPIESS_REVISION for row in wanted):
        raise ValueError("CIEMPIESS manifest revision differs from the pinned shards")
    pending = {row["source_id"]: row for row in wanted}
    if len(pending) != len(wanted):
        raise ValueError("Duplicate CIEMPIESS source IDs")
    CACHE.mkdir(parents=True, exist_ok=True)
    ok, bad = 0, []
    for index, expected_hash in enumerate(CIEMPIESS_SHARDS):
        name = f"train-{index:05d}-of-00004.parquet"
        cached = CACHE / f"ciempiess_light_{CIEMPIESS_REVISION[:8]}_{name}"
        if not cached.is_file() or sha256(cached) != expected_hash:
            partial = cached.with_suffix(".partial")
            print(f"  fetching pinned CIEMPIESS shard {index + 1}/4", flush=True)
            _download(f"{HF_FILES}/{CIEMPIESS_DATASET}/resolve/{CIEMPIESS_REVISION}/ciempiess_light/{name}", partial)
            if sha256(partial) != expected_hash:
                raise ValueError(f"CIEMPIESS source shard hash mismatch: {name}")
            partial.replace(cached)
        for batch in parquet.ParquetFile(cached).iter_batches(batch_size=32, columns=["audio_id", "audio"]):
            for source in batch.to_pylist():
                row = pending.pop(source["audio_id"], None)
                if row is None:
                    continue
                temporary = work / f"{row['stem']}.src"
                temporary.write_bytes(source["audio"]["bytes"])
                output = dest / f"{row['stem']}.wav"
                to_wav(temporary, output, int(row["sample_rate"]))
                temporary.unlink()
                if matches_manifest(output, row):
                    ok += 1
                else:
                    bad.append((row["stem"], row.get("pcm_sha256") or row["sha256"], pcm_sha256(output)))
        print(f"  CIEMPIESS shard {index + 1}/4: {ok} selected clips verified", flush=True)
    return ok, bad, list(pending)


def from_manifest(args, dest, work):
    """Decode the pinned sources again and check the manifest's PCM hashes.

    A different decoder can also fail the check.
    """
    with open(args.from_manifest, encoding="utf-8", newline="") as f:
        want = list(csv.DictReader(f))
    if not want:
        sys.exit(f"{args.from_manifest} is empty")

    fetchable = [r for r in want if r["corpus"] == "ciempiess_light"]
    cv = [r for r in want if r["corpus"] == "common_voice_es"]
    skipped = [r for r in want
               if r["corpus"] not in ("ciempiess_light", "common_voice_es")]
    if skipped:
        print(f"{len(skipped)} clips are not hub-fetchable "
              f"({sorted({r['corpus'] for r in skipped})}); they need a local "
              f"corpus and are skipped")

    ok, bad, missing = _ciempiess_manifest_audio(fetchable, dest, work) if fetchable else (0, [], [])

    if cv:
        # The Common Voice half comes from the pinned tarball.
        _, tar = _cv_cache_files()
        prefix = f"{CV_LOCALE}_{CV_SPLIT}_0/"
        for n, w in enumerate(cv, start=1):
            out = dest / f"{w['stem']}.wav"
            tmp = work / f"{w['stem']}.src"
            try:
                _extract_member(tar, prefix + w["source_id"], tmp)
            except KeyError:
                missing.append(w["source_id"])
                continue
            to_wav(tmp, out, int(w["sample_rate"]))
            tmp.unlink(missing_ok=True)
            if not matches_manifest(out, w):
                bad.append((w["stem"], w.get("pcm_sha256") or w["sha256"], pcm_sha256(out)))
            else:
                ok += 1
            if n % 25 == 0 or n == len(cv):
                print(f"  common_voice_es: {n}/{len(cv)} clips", flush=True)

    print(f"\n{ok}/{len(fetchable) + len(cv)} clips fetched and hash-verified")
    if missing:
        print(f"MISSING upstream: {len(missing)} ({missing[:5]} ...)")
    if bad:
        print(f"HASH MISMATCH on {len(bad)} clips; decoded audio differs from "
              f"the manifest. Source or decoder differences require investigation:")
        for stem, want_h, got_h in bad[:10]:
            print(f"  {stem}: expected {want_h[:16]}... got {got_h[:16]}...")
    return 0 if (ok and not bad and not missing) else 1


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--source", choices=sorted(COLLECTORS))
    ap.add_argument("--root", help="extracted corpus directory (local sources)")
    ap.add_argument("--tsv", default="validated.tsv",
                    help="Common Voice transcript file to select from")
    ap.add_argument("--corpus-version", default="",
                    help="corpus release identifier to record in the manifest, "
                         "e.g. 'cv-corpus-17.0-2024-03-15'. Fetched sources "
                         "fill this in themselves.")
    ap.add_argument("--speakers", type=int, default=20)
    ap.add_argument("--per-speaker", type=int, default=2)
    ap.add_argument("--rate", type=int, default=TARGET_RATE)
    ap.add_argument("--dest", default=str(DEST))
    ap.add_argument("--append", action="store_true",
                    help="add to the existing tier and manifest instead of "
                         "replacing them (used to combine two corpora)")
    ap.add_argument("--from-manifest",
                    help="re-fetch and hash-verify an existing manifest "
                         "instead of selecting a new sample (upstream decoder audit)")
    args = ap.parse_args()

    if not have_ffmpeg():
        sys.exit("ffmpeg not found on PATH; needed to decode and resample")

    dest = Path(args.dest)
    dest.mkdir(parents=True, exist_ok=True)
    work = dest / "_work"
    work.mkdir(exist_ok=True)

    try:
        if args.from_manifest:
            return from_manifest(args, dest, work)

        if not args.source:
            ap.error("--source is required unless --from-manifest is given")
        if args.source not in HUB_SOURCES and not args.root:
            ap.error(f"--root is required for --source {args.source}")

        picks = COLLECTORS[args.source](args)
        if not picks:
            sys.exit("no clips selected")
        print(f"selected {len(picks)} clips; fetching")

        rows = materialise(picks, dest, args.rate, work)
        if not rows:
            sys.exit("nothing was fetched")
    finally:
        shutil.rmtree(work, ignore_errors=True)

    manifest = dest / "manifest.csv"
    prov_path = dest / "provenance.json"
    # From this run's rows: the merged manifest also holds other sources.
    new_rows = list(rows)
    if args.append and manifest.exists():
        with open(manifest, encoding="utf-8", newline="") as f:
            rows = [r for r in csv.DictReader(f)
                    if r["stem"] not in {x["stem"] for x in new_rows}] + rows
        prov = json.loads(prov_path.read_text()) if prov_path.exists() else {}
        sources = prov.get("sources", [])
    else:
        sources = []

    rows.sort(key=lambda r: r["stem"])
    with open(manifest, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=MANIFEST_FIELDS)
        w.writeheader()
        w.writerows(rows)

    total = sum(float(r["duration_s"]) for r in rows)
    sources = [s for s in sources if s["source"] != args.source]
    sources.append({
        "source": args.source,
        # A local path is of no use elsewhere: only its last component is
        # recorded.
        "dataset": (CIEMPIESS_DATASET if args.source == "ciempiess_hf"
                    else CV_DATASET if args.source == "common_voice_hf"
                    else Path(args.root).name if args.root else None),
        "corpus_version": next(
            (r["corpus_version"] for r in new_rows if r["corpus_version"]), ""),
        "selection_from": (f"{CV_SPLIT}.tsv"
                           if args.source == "common_voice_hf"
                           else args.tsv if args.source == "common_voice"
                           else None),
        "downloaded": _dt.date.today().isoformat(),
        "clips": len(new_rows),
    })
    prov_path.write_text(json.dumps({
        "sources": sources,
        "selection": "deterministic blake2b rank over speaker and clip id, "
                     "speakers stratified by gender",
        "verification": "sha256 per clip in manifest.csv; "
                        "sample_public.py --from-manifest re-fetches and checks",
        "speakers": len({r["speaker"] for r in rows}),
        "recordings": len(rows),
        "total_audio_s": round(total, 1),
        "target_rate_hz": args.rate,
    }, indent=2))

    print(f"\n{len(rows)} recordings, {len({r['speaker'] for r in rows})} "
          f"speakers, {total / 60:.1f} min -> {dest}")
    print("next: python generate_references.py && python compare.py")
    return 0


if __name__ == "__main__":
    sys.exit(main())
