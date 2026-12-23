"""Speaker-disjoint partition of a real-speech tier: parameters are tuned on
the `calib` speakers and scored on the `eval` speakers.

One bit of a BLAKE2b hash of the speaker id gives the subset, so new speakers
move nobody. The stem holds the id: `cp04_07` is of speaker `cp04`.

Usage:
  python split.py --dir wavs/public
  python split.py --dir wavs/public --save baseline.json
  python split.py --dir wavs/public --against baseline.json
  from split import half_for, speaker_of
"""

import hashlib
import json
import re
from collections import defaultdict
from pathlib import Path

HERE = Path(__file__).parent
PUBLIC = HERE / "wavs" / "public"
REAL = HERE / "wavs" / "real"

# Public tier: "cp<NN>_<MM>" (CIEMPIESS Light) and "cv<NN>_<MM>" (Common
# Voice). Secondary tier: "sp<N>_<MM>", with "short" and "long" in older
# caches.
_PATTERNS = (
    (re.compile(r"^(sp\d+)_(?:\d+|short|long)$"), "spontaneous"),
    (re.compile(r"^(cp\d+)_\d+$"), "ciempiess_light"),
    (re.compile(r"^(cv\d+)_\d+$"), "common_voice_es"),
)


def speaker_of(stem):
    """Speaker identifier for a recording stem, or None if unrecognised."""
    for pat, _ in _PATTERNS:
        m = pat.match(stem)
        if m:
            return m.group(1)
    return None


def corpus_of(stem):
    for pat, corpus in _PATTERNS:
        if pat.match(stem):
            return corpus
    return None


def _rank(speaker):
    """Stable pseudo-random ordering key for a speaker."""
    return hashlib.blake2b(speaker.encode("utf-8"), digest_size=8).hexdigest()


def _bit(speaker):
    """One hash bit per speaker: 0 -> calib, 1 -> eval."""
    h = hashlib.blake2b(speaker.encode("utf-8"), digest_size=8).digest()
    return h[0] & 1


def partition(stems, rule="hashbit"):
    """Return {speaker: 'calib'|'eval'}, stratified by corpus.

    `hashbit` takes one bit of each speaker's own hash: the partition is stable
    when speakers are added, and balanced only in expectation. `alternate`
    assigns speakers in hash order: balanced exactly, but a new speaker moves
    others.
    """
    by_corpus = defaultdict(set)
    for s in stems:
        spk, cor = speaker_of(s), corpus_of(s)
        if spk and cor:
            by_corpus[cor].add(spk)

    assignment = {}
    for corpus, speakers in sorted(by_corpus.items()):
        if rule == "alternate":
            for i, spk in enumerate(sorted(speakers, key=_rank)):
                assignment[spk] = "calib" if i % 2 == 0 else "eval"
        elif rule == "hashbit":
            for spk in sorted(speakers):
                assignment[spk] = "eval" if _bit(spk) else "calib"
        else:
            raise ValueError(f"unknown partition rule {rule!r}")
    return assignment


def half_for(stem, assignment):
    spk = speaker_of(stem)
    return assignment.get(spk) if spk else None


def load_assignment(wav_dir=REAL, rule="hashbit"):
    stems = sorted(p.stem for p in Path(wav_dir).glob("*.wav"))
    return partition(stems, rule), stems


def main():
    import argparse
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dir", default=str(PUBLIC), help="directory of recordings")
    ap.add_argument("--rule", choices=["hashbit", "alternate"],
                    default="hashbit",
                    help="hashbit uses one bit of each speaker's hash and is "
                         "stable when speakers are added; alternate is the "
                         "earlier rule")
    ap.add_argument("--quiet", action="store_true",
                    help="summary only, without the per-recording table")
    ap.add_argument("--save", metavar="PATH",
                    help="write {speaker: half} as JSON, to be compared "
                         "against a later partition with --against")
    ap.add_argument("--against", metavar="PATH",
                    help="partition saved with --save; prints the speakers "
                         "that changed half")
    args = ap.parse_args()

    assignment, stems = load_assignment(args.dir, args.rule)
    if not stems:
        print("no recordings in", args.dir)
        return 1
    if not args.quiet:
        print(f"{'stem':<14}{'speaker':<10}{'corpus':<18}{'half':<8}")
        for s in stems:
            print(f"{s:<14}{str(speaker_of(s)):<10}{str(corpus_of(s)):<18}"
                  f"{str(half_for(s, assignment)):<8}")
    for half in ("calib", "eval"):
        spks = sorted(k for k, v in assignment.items() if v == half)
        recs = [s for s in stems if half_for(s, assignment) == half]
        print(f"\n{half}: {len(spks)} speakers, {len(recs)} recordings")
        print("  speakers:", " ".join(spks))

    # The other rule, for comparison.
    other = "alternate" if args.rule == "hashbit" else "hashbit"
    alt = partition(stems, other)
    moved_rule = sorted(s for s in assignment if alt.get(s) != assignment[s])
    print(f"\nagainst the '{other}' rule on these same speakers: "
          f"{len(moved_rule)} of {len(assignment)} differ")

    if args.against:
        before = json.loads(Path(args.against).read_text())
        old = set(before)
        new = set(assignment)
        kept = sorted(s for s in old & new if before[s] == assignment[s])
        moved = sorted(s for s in old & new if before[s] != assignment[s])
        added = sorted(new - old)
        dropped = sorted(old - new)
        print(f"\ndiff against {args.against}:")
        print(f"  {len(old)} speakers before, {len(new)} after "
              f"({len(added)} added, {len(dropped)} dropped)")
        print(f"  of the {len(old & new)} in both: {len(kept)} kept their "
              f"half, {len(moved)} moved")
        if moved:
            print("  moved: " + " ".join(
                f"{s}({before[s]}->{assignment[s]})" for s in moved))
        if dropped:
            print("  dropped: " + " ".join(dropped))

    if args.save:
        Path(args.save).write_text(json.dumps(assignment, indent=1, sort_keys=True))
        print("\nwrote", args.save)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
