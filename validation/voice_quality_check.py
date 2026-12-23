"""HNR, jitter, shimmer and median F0 against Praat's Voice Report.

The signals are sustained vowels with a Rosenberg source of known jitter and
shimmer. Exits with 1 beyond the limits in MEASURES.
"""
import csv, os, subprocess, sys, tempfile
from pathlib import Path
import numpy as np
import parselmouth
from parselmouth.praat import call
from synthesize import rosenberg_train, resonator, SR, write_wav

HERE = Path(__file__).parent
CORE = HERE.parent / "core"
EXE = CORE / ("target/release/examples/voice_report"
              + (".exe" if os.name == "nt" else ""))
VQ = HERE / "wavs" / "vq"

# Without perturbation both programs report the numerical floor of their
# arithmetic, so HNR is not compared.
HNR_EXEMPT_CONDITIONS = {"vq_clean_150", "vq_clean_220"}

# Sustained /a/: (name, f0, jitter, shimmer).
FORMANTS = [(700, 80), (1220, 90), (2600, 120), (3500, 160)]
CASES = [
    ("vq_clean_150", 150, 0.0, 0.0),
    ("vq_jit005_150", 150, 0.005, 0.0),
    ("vq_jit01_150", 150, 0.01, 0.0),
    ("vq_shim05_150", 150, 0.0, 0.05),
    ("vq_shim10_150", 150, 0.0, 0.10),
    ("vq_jit01_shim05_120", 120, 0.01, 0.05),
    ("vq_clean_220", 220, 0.0, 0.0),
    ("vq_jit01_220", 220, 0.01, 0.0),
]

def synth(f0, jitter, shimmer, dur_s=1.5):
    src = rosenberg_train(f0, dur_s, jitter=jitter, shimmer=shimmer, seed=41)
    x = src
    for f, bw in FORMANTS:
        x = resonator(x, f, bw)
    x /= np.max(np.abs(x)) + 1e-9
    return 0.9 * x

def praat_report(path, f0min=75, f0max=600):
    snd = parselmouth.Sound(str(path))
    pitch = snd.to_pitch_cc(pitch_floor=f0min, pitch_ceiling=f0max)
    pp = call([snd, pitch], "To PointProcess (cc)")
    jitter = call(pp, "Get jitter (local)", 0, 0, 1e-4, 0.02, 1.3)
    shimmer = call([snd, pp], "Get shimmer (local)", 0, 0, 1e-4, 0.02, 1.3, 1.6)
    # The ac method, as in openphon, with the same 6 periods per window.
    harm = call(snd, "To Harmonicity (ac)", 0.01, f0min, 0.1, 6.0)
    vals = harm.values[harm.values != -200]
    hnr = float(np.mean(vals)) if vals.size else float("nan")
    # F0 from the ac tracker, as in the other checks: the cc pitch above only
    # serves the point process.
    pitch_ac = snd.to_pitch_ac(pitch_floor=f0min, pitch_ceiling=f0max)
    median_f0 = float(call(pitch_ac, "Get quantile", 0, 0, 0.50, "Hertz"))
    return hnr, float(jitter), float(shimmer), median_f0

def openphon_report(path):
    out = subprocess.run([str(EXE), str(path)], check=True, capture_output=True, text=True).stdout
    d = {r[0]: r[1] for r in csv.reader(out.strip().splitlines()[1:])}
    return (float(d["hnr_db"]), float(d["jitter_local"]), float(d["shimmer_local"]),
            float(d["median_f0_hz"]))

# Absolute deviation from Praat: limit of the mean over the files, and of each
# file.
MEASURES = [
    ("HNR", " (dB)", 2.0, 3.0),
    ("jitter local", "", 0.002, 0.0005),
    ("shimmer local", "", 0.010, 0.005),
    # As in compare.py for the mean.
    ("median F0", " (Hz)", 2.0, 0.5),
]

def gates(rows):
    """(label, value, limit, passed, files beyond it) for each gate."""
    out = []
    for i, (measure, unit, mean_limit, file_limit) in enumerate(MEASURES):
        off = {name: abs(op[i] - pr[i]) for name, _, _, op, pr in rows
               if i or name not in HNR_EXEMPT_CONDITIONS}
        # An undefined deviation fails.
        beyond = [name for name, d in off.items() if not d < file_limit]
        mean, largest = float(np.mean(list(off.values()))), float(np.max(list(off.values())))
        out.append((f"{measure} mean abs deviation{unit}", mean, mean_limit, mean < mean_limit, []))
        out.append((f"{measure} of each file{unit}", largest, file_limit, not beyond, beyond))
    return out

def main():
    VQ.mkdir(parents=True, exist_ok=True)
    rows = []
    for name, f0, jit, shim in CASES:
        s = synth(f0, jit, shim)
        path = VQ / f"{name}.wav"
        # write 16-bit PCM
        import wave, struct
        with wave.open(str(path), "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
            w.writeframes(struct.pack(f"<{len(s)}h", *(int(max(-1,min(1,v))*32767) for v in s)))
        op = openphon_report(path)
        pr = praat_report(path)
        rows.append((name, jit, shim, op, pr))

    print(f"{'file':<24}{'jit_in':>7}{'shim_in':>8}"
          f"{'HNR op':>8}{'HNR pr':>8}{'jit op':>9}{'jit pr':>9}{'shim op':>9}{'shim pr':>9}"
          f"{'F0 op':>8}{'F0 pr':>8}")
    for name, jit, shim, op, pr in rows:
        exempt = name in HNR_EXEMPT_CONDITIONS
        print(f"{name:<24}{jit:>7.3f}{shim:>8.3f}"
              f"{op[0]:>8.1f}{pr[0]:>8.1f}{op[1]:>9.5f}{pr[1]:>9.5f}{op[2]:>9.5f}{pr[2]:>9.5f}"
              f"{op[3]:>8.2f}{pr[3]:>8.2f}" + ("  (HNR exempt)" if exempt else ""))

    print(f"\nHNR over {len(rows) - len(HNR_EXEMPT_CONDITIONS)} of {len(rows)} files; "
          f"{sorted(HNR_EXEMPT_CONDITIONS)} exempt by condition")
    print("\nparity gates:")
    ok = True
    for label, val, gate, passed, files in gates(rows):
        ok &= passed
        print(f"  {label:<36}{val:>10.5f}  (gate < {gate})  {'PASS' if passed else 'FAIL'}"
              + (f"  {', '.join(files)}" if files else ""))
    print("\nRESULT:", "PASS" if ok else "FAIL")
    return 0 if ok else 1

if __name__ == "__main__":
    sys.exit(main())
