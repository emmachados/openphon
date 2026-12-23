#!/usr/bin/env python3
"""Copy the files chosen for publication into a new directory without history.

The research repository's .git and the rest of validation/ stay out. Inspect
the output before publishing. No network operations occur.
"""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parent.parent
TOP_LEVEL = {"README.md", "LICENSE", ".gitignore", "CHANGELOG.md", "CITATION.cff"}
DOCS = {"GUIDE.md", "PRIVACY.md", "PRAAT_GRID.md", "VALIDATION.md", "RELEASE.md", "STORE_LISTING.md", "index.html", "privacy.html"}
VALIDATION = {
    ".gitignore", "README.md", "compare.py", "gridalign.py", "split.py",
    "synthesize.py", "generate_references.py", "sample_public.py",
    "release_check.py", "test_release_check.py", "voice_quality_check.py",
    "spectral_check.py", "formant_grid.py", "partition_public.json",
    "release_report.json", "release_voice_quality.txt", "release_spectral.txt",
    "wavs/public/manifest.csv", "wavs/public/provenance.json",
    "audio_identity.py", "test_audio_identity.py", "test_sample_public.py",
    "fetch_public.py", "test_fetch_public.py", "public_audio_archive.json", "PUBLIC_AUDIO_LICENSES.md",
    "formant_evidence.py", "test_formant_evidence.py", "release_formant_grid.json",
    "formant_diagnosis.py", "test_formant_diagnosis.py", "release_formant_diagnosis.json",
    "release_formant_calibration.json",
    "release_resampling_check.json",
    "resampling_check.py", "test_resampling_check.py", "release_resampling_invariants.json",
    "release_resampling_calibration.json",
    "root_solver_check.py", "test_root_solver_check.py", "release_root_solver_check.json",
    "release_root_calibration.json",
    "formant_transitions.py", "test_formant_transitions.py",
    "temporal_formants.py", "test_temporal_formants.py", "temporal_formant_protocol.json",
    "temporal_formant_check.py", "test_temporal_formant_check.py",
    "release_temporal_formant_check.json",
    "temporal_formant_challenge.py", "test_temporal_formant_challenge.py",
    "release_temporal_formant_challenge.json",
    "egg_check.py", "egg_corpora.py", "egg_octave.py", "egg_octave_heldout.json",
    "egg_octave_ptdb.json", "egg_voicing.py", "hillenbrand_files.json",
    "hillenbrand_formants.py", "laryngograph_pitch.py", "matched_span.py",
    "period_doubling.py", "pitch_corpora.py", "pulse_methods.py",
    "pulse_output.patch", "pvqd_selection.json", "shimmer_amplitude.py",
    "test_compare.py", "test_egg_octave.py", "test_egg_voicing.py",
    "test_formant_grid.py", "test_gridalign.py", "test_hillenbrand_formants.py",
    "test_laryngograph_pitch.py", "test_matched_span.py", "test_period_doubling.py",
    "test_pitch_corpora.py", "test_praat_interop.py", "test_split.py",
    "test_synthesize.py", "test_voice_quality_check.py", "test_voicing_diagnosis.py",
    "voicing_diagnosis.py",
    "reference_position.py", "reference_positions.json", "test_reference_position.py",
    "heldout_voicing.py", "heldout_voicing.json", "test_heldout_voicing.py",
}
EXCLUDED_PARTS = {
    "build", "target", ".dart_tool", ".git", ".gradle", "Pods", "ephemeral",
    "__pycache__", "xcuserdata", "node_modules",
}
PRIVATE_SUFFIXES = {".jks", ".keystore", ".p12", ".mobileprovision", ".wav", ".zip"}


def selected(path):
    if any(part in EXCLUDED_PARTS for part in path.parts):
        return False
    if path.suffix.lower() in PRIVATE_SUFFIXES:
        return False
    if path.name in {"key.properties", "local.properties", ".env"}:
        return False
    if len(path.parts) == 1:
        return path.name in TOP_LEVEL
    if path.parts[0] in {"app", "core", "cli", "scripts"}:
        return True
    if path.parts[0] == ".github":
        return path.parts[1] == "workflows"
    if path.parts[0] == "docs":
        return len(path.parts) == 2 and path.name in DOCS
    return path.parts[0] == "validation" and path.relative_to("validation").as_posix() in VALIDATION


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    destination = args.destination.resolve()
    if destination.exists():
        parser.error("Destination must not exist; existing work is never overwritten")
    candidates = subprocess.check_output(
        ["git", "ls-files", "-co", "--exclude-standard", "-z"], cwd=ROOT,
    ).decode().split("\0")
    paths = sorted({Path(name) for name in candidates if name and selected(Path(name))})
    destination.mkdir(parents=True)
    manifest = {}
    for relative in paths:
        source = ROOT / relative
        if source.is_symlink() or not source.is_file():
            raise RuntimeError(f"Source is not a regular file: {relative}")
        target = destination / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)
        manifest[relative.as_posix()] = hashlib.sha256(target.read_bytes()).hexdigest()
    (destination / "SOURCE_MANIFEST.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"Copied {len(paths)} files to {destination}; no Git history was copied")


if __name__ == "__main__":
    main()
