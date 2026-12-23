//! Writes the signals of the pulse-method comparison in docs/VALIDATION.md,
//! with the true jitter and shimmer of each in a truth.csv beside it. Run with
//! `OPENPHON_PULSE_SIGNALS=<dir> cargo test --release --test pulse_signals -- --ignored`,
//! then `validation/pulse_methods.py <dir>`.

mod common;
use common::*;
use openphon_core::wav::write_wav_16;

const VOWEL_I: [(f64, f64); 4] = [
    (270.0, 60.0),
    (2290.0, 90.0),
    (3010.0, 150.0),
    (3500.0, 200.0),
];
const VOWEL_U: [(f64, f64); 4] = [
    (300.0, 60.0),
    (870.0, 80.0),
    (2240.0, 120.0),
    (3300.0, 200.0),
];

fn out_dir(set: &str) -> String {
    let root = std::env::var("OPENPHON_PULSE_SIGNALS").expect("set OPENPHON_PULSE_SIGNALS");
    let dir = format!("{root}/{set}");
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

/// Unfiltered pulse sources with injected jitter or shimmer.
#[test]
#[ignore = "writes WAV files; run with OPENPHON_PULSE_SIGNALS set"]
fn pulse_trains() {
    let dir = out_dir("pulse_trains");
    let mut csv = String::from("file,sr,f0,jitter_in,shimmer_in,true_jitter,true_shimmer\n");
    for sr in [16000u32, 44100] {
        for f0 in [100.0f64, 150.0, 220.0, 300.0] {
            for (j, s) in [
                (0.005, 0.0),
                (0.01, 0.0),
                (0.02, 0.0),
                (0.0, 0.02),
                (0.0, 0.05),
                (0.0, 0.1),
            ] {
                let p = Perturbed::new(f0, 1.5, j, s, 11);
                let x = scale_to_peak(&p.source(sr, 1.5, f0 * 1.1, -12.0), 0.5);
                let name = format!("t_{sr}_{f0}_{j}_{s}.wav");
                write_wav_16(&format!("{dir}/{name}"), &x, sr).unwrap();
                csv += &format!(
                    "{name},{sr},{f0},{j},{s},{},{}\n",
                    p.true_jitter(1.5),
                    p.true_shimmer(1.5)
                );
            }
        }
    }
    std::fs::write(format!("{dir}/truth.csv"), csv).unwrap();
}

/// The same perturbations through /a/, /i/ and /u/ resonators.
#[test]
#[ignore = "writes WAV files; run with OPENPHON_PULSE_SIGNALS set"]
fn vowels() {
    let dir = out_dir("vowels");
    let mut csv = String::from("file,sr,f0,vowel,jitter_in,shimmer_in,true_jitter,true_shimmer\n");
    for sr in [16000u32, 44100] {
        for f0 in [100.0f64, 150.0, 220.0, 300.0] {
            for (vn, v) in [("a", &VOWEL_A), ("i", &VOWEL_I), ("u", &VOWEL_U)] {
                for (j, s) in [
                    (0.005, 0.0),
                    (0.01, 0.0),
                    (0.02, 0.0),
                    (0.0, 0.02),
                    (0.0, 0.05),
                    (0.0, 0.1),
                ] {
                    let p = Perturbed::new(f0, 1.5, j, s, 11);
                    let src = p.source(sr, 1.5, f0 * 1.1, -12.0);
                    let x = scale_to_peak(&filter_vowel(&src, v, sr as f64), 0.5);
                    let name = format!("v_{sr}_{f0}_{vn}_{j}_{s}.wav");
                    write_wav_16(&format!("{dir}/{name}"), &x, sr).unwrap();
                    csv += &format!(
                        "{name},{sr},{f0},{vn},{j},{s},{},{}\n",
                        p.true_jitter(1.5),
                        p.true_shimmer(1.5)
                    );
                }
            }
        }
    }
    std::fs::write(format!("{dir}/truth.csv"), csv).unwrap();
}

/// Synthetic connected speech: flat or gliding F0, static /a/ or moving
/// formants, white noise and voiced chunks.
const DUR: f64 = 1.5;

fn f0_at(base: f64, glide: bool, t: f64) -> f64 {
    if glide {
        base * 2f64.powf(4.0 / 12.0 * (TAU * 0.7 * t).sin())
    } else {
        base
    }
}

fn periods(base: f64, glide: bool, jitter: f64, seed: u64) -> Vec<f64> {
    let mut g = Lcg::new(seed);
    let (mut out, mut t) = (Vec::new(), 0.0);
    while t < DUR + 0.05 {
        let p = (1.0 + jitter * g.normal()) / f0_at(base, glide, t);
        out.push(p);
        t += p;
    }
    out
}

fn true_jitter(p: &[f64]) -> f64 {
    let (mut t, mut k) = (0.0, 0);
    while k < p.len() && t + p[k] <= DUR {
        t += p[k];
        k += 1;
    }
    let p = &p[..k];
    let d: Vec<f64> = p
        .windows(2)
        .filter(|w| (w[0] / w[1]).max(w[1] / w[0]) <= 1.3)
        .map(|w| (w[1] - w[0]).abs())
        .collect();
    mean(&d) / mean(p)
}

fn formants_at(t: f64, moving: bool) -> [(f64, f64); 4] {
    if !moving {
        return VOWEL_A;
    }
    let keys: [(f64, [(f64, f64); 4]); 4] = [
        (0.3, VOWEL_A),
        (0.6, VOWEL_I),
        (1.0, VOWEL_U),
        (1.4, VOWEL_A),
    ];
    if t <= keys[0].0 {
        return keys[0].1;
    }
    for w in keys.windows(2) {
        let ((t0, a), (t1, b)) = (w[0], w[1]);
        if t <= t1 {
            let x = (t - t0) / (t1 - t0);
            let mut out = [(0.0, 0.0); 4];
            for i in 0..4 {
                out[i] = (
                    a[i].0 + x * (b[i].0 - a[i].0),
                    a[i].1 + x * (b[i].1 - a[i].1),
                );
            }
            return out;
        }
    }
    keys[3].1
}

fn filter_moving(x: &[f64], sr: f64, moving: bool) -> Vec<f64> {
    let mut state = [(0.0f64, 0.0f64); 4];
    x.iter()
        .enumerate()
        .map(|(i, &v)| {
            let mut s = v;
            for (k, &(f, bw)) in formants_at(i as f64 / sr, moving).iter().enumerate() {
                let r = (-std::f64::consts::PI * bw / sr).exp();
                let b1 = 2.0 * r * (TAU * f / sr).cos();
                let b2 = -r * r;
                let (y1, y2) = state[k];
                let y = (1.0 - b1 - b2) * s + b1 * y1 + b2 * y2;
                state[k] = (y, y1);
                s = y;
            }
            s
        })
        .collect()
}

fn gate(x: &mut [f64], sr: f64) {
    let chunks = [(0.05, 0.45), (0.6, 1.0), (1.15, 1.45)];
    let r = 0.01;
    for (i, v) in x.iter_mut().enumerate() {
        let t = i as f64 / sr;
        let mut g = 0.0f64;
        for &(a, b) in &chunks {
            let e = if t < a || t > b {
                0.0
            } else if t < a + r {
                0.5 - 0.5 * (std::f64::consts::PI * (t - a) / r).cos()
            } else if t > b - r {
                0.5 - 0.5 * (std::f64::consts::PI * (b - t) / r).cos()
            } else {
                1.0
            };
            g = g.max(e);
        }
        *v *= g;
    }
}

#[test]
#[ignore = "writes WAV files; run with OPENPHON_PULSE_SIGNALS set"]
fn connected() {
    let dir = out_dir("connected");
    let mut csv = String::from("file,sr,f0,cond,jitter_in,true_jitter\n");
    let conds: [(&str, bool, bool, Option<f64>, bool); 10] = [
        ("flat_a", false, false, None, false),
        ("flat_a_snr30", false, false, Some(30.0), false),
        ("flat_a_snr20", false, false, Some(20.0), false),
        ("glide_moving_snr30", true, true, Some(30.0), false),
        ("glide_a", true, false, None, false),
        ("flat_moving", false, true, None, false),
        ("glide_moving", true, true, None, false),
        ("glide_moving_snr20", true, true, Some(20.0), false),
        ("glide_moving_snr10", true, true, Some(10.0), false),
        ("glide_moving_chunks", true, true, None, true),
    ];
    for sr in [16000u32, 44100] {
        for base in [110.0f64, 210.0] {
            for j in [0.0, 0.005, 0.01, 0.02] {
                for (name, glide, moving, snr, chunks) in conds {
                    let p = periods(base, glide, j, 11);
                    let srf = sr as f64;
                    let phase = glottal_phase(&p, srf, (srf * DUR) as usize);
                    let src = harmonic_source(
                        &phase,
                        base * 2f64.powf(4.0 / 12.0) * 1.1,
                        srf,
                        -12.0,
                        None,
                    );
                    let mut x = filter_moving(&src, srf, moving);
                    if let Some(s) = snr {
                        x = add_noise(&x, s, 5);
                    }
                    if chunks {
                        gate(&mut x, srf);
                    }
                    let x = scale_to_peak(&x, 0.5);
                    let file = format!("c_{sr}_{base}_{name}_{j}.wav");
                    write_wav_16(&format!("{dir}/{file}"), &x, sr).unwrap();
                    csv += &format!("{file},{sr},{base},{name},{j},{}\n", true_jitter(&p));
                }
            }
        }
    }
    std::fs::write(format!("{dir}/truth.csv"), csv).unwrap();
}
