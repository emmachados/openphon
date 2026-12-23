"""Write Praat's reference tracks for every WAV in wavs/, through parselmouth.

refs/<name>.pitch.csv has time and F0 (0 = unvoiced) and
refs/<name>.formant.csv time and F1 to F5 (0 = missing), at openphon's default
settings. F4 and F5 serve the scores against known poles, where a spurious pole
can take the label F3.
"""

import csv
import math
from pathlib import Path

import parselmouth

HERE = Path(__file__).parent
WAVS = HERE / "wavs"
REFS = HERE / "refs"

TIME_STEP = 0.01
PITCH_FLOOR = 75
PITCH_CEILING = 600
MAX_FORMANTS = 5
FORMANT_CEILING = 5500
WINDOW_LENGTH = 0.025
PRE_EMPHASIS = 50

# Every estimated pole is written.
N_FORMANT_COLS = MAX_FORMANTS


SUBDIRS = ("", "stress", "real", "public")


def main():
    REFS.mkdir(exist_ok=True)
    wavs = []
    for sub in SUBDIRS:
        (REFS / sub).mkdir(exist_ok=True)
        wavs += sorted((WAVS / sub).glob("*.wav"))
    for wav in wavs:
        snd = parselmouth.Sound(str(wav))

        pitch = snd.to_pitch(
            time_step=TIME_STEP,
            pitch_floor=PITCH_FLOOR,
            pitch_ceiling=PITCH_CEILING,
        )
        f0 = pitch.selected_array["frequency"]  # 0 where unvoiced
        sub = f"{wav.parent.name}/" if wav.parent != WAVS else ""
        with open(REFS / f"{sub}{wav.stem}.pitch.csv", "w", newline="") as f:
            w = csv.writer(f)
            w.writerow(["time_s", "f0_hz"])
            for t, v in zip(pitch.xs(), f0):
                w.writerow([f"{t:.6f}", f"{v:.3f}"])

        fm = snd.to_formant_burg(
            time_step=TIME_STEP,
            max_number_of_formants=MAX_FORMANTS,
            maximum_formant=FORMANT_CEILING,
            window_length=WINDOW_LENGTH,
            pre_emphasis_from=PRE_EMPHASIS,
        )
        with open(REFS / f"{sub}{wav.stem}.formant.csv", "w", newline="") as f:
            w = csv.writer(f)
            w.writerow(["time_s"] + [f"f{i}_hz" for i in range(1, N_FORMANT_COLS + 1)]
                       + [f"b{i}_hz" for i in range(1, N_FORMANT_COLS + 1)])
            for t in fm.xs():
                row = [f"{t:.6f}"]
                for i in range(1, N_FORMANT_COLS + 1):
                    v = fm.get_value_at_time(i, t)
                    row.append("0.000" if (v is None or math.isnan(v)) else f"{v:.3f}")
                for i in range(1, N_FORMANT_COLS + 1):
                    bw = fm.get_bandwidth_at_time(i, t)
                    row.append("nan" if (bw is None or not math.isfinite(bw)) else repr(float(bw)))
                w.writerow(row)
        print("refs for", wav.stem)


if __name__ == "__main__":
    main()
