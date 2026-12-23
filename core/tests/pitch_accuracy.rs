//! F0 tracking against signals whose F0 is known exactly.

mod common;

use common::*;
use openphon_core::pitch::{
    F0Params, F0Track, MAX_VOICED_CANDIDATES, track_f0, track_f0_candidates,
};

fn track(x: &[f64], sr: u32) -> F0Track {
    track_f0(x, sr, &F0Params::default())
}

fn with_range(f0_min_hz: f64, f0_max_hz: f64) -> F0Params {
    F0Params {
        f0_min_hz,
        f0_max_hz,
        ..Default::default()
    }
}

/// (time, F0) of the frames whose centre lies in `[t0, t1]`.
fn frames_in(t: &F0Track, t0: f64, t1: f64) -> Vec<(f64, f64)> {
    t.times_s
        .iter()
        .zip(&t.f0_hz)
        .filter(|(time, _)| **time >= t0 && **time <= t1)
        .map(|(a, b)| (*a, *b))
        .collect()
}

/// Voiced fraction, median and largest absolute error in cents over
/// `[t0, t1]`.
fn score(t: &F0Track, t0: f64, t1: f64, truth: impl Fn(f64) -> f64) -> (f64, f64, f64) {
    let frames = frames_in(t, t0, t1);
    assert!(!frames.is_empty(), "no frames in [{t0}, {t1}]");
    let errors: Vec<f64> = frames
        .iter()
        .filter(|(_, f)| *f > 0.0)
        .map(|(time, f)| cents(*f, truth(*time)).abs())
        .collect();
    let voiced = errors.len() as f64 / frames.len() as f64;
    let worst = errors.iter().fold(0.0f64, |m, e| m.max(*e));
    let med = if errors.is_empty() {
        f64::NAN
    } else {
        median(&errors)
    };
    (voiced, med, worst)
}

#[test]
fn steady_vowels_are_tracked_within_cents_across_rates() {
    for sr in [16000, 22050, 44100, 48000] {
        for f0 in [
            78.0, 100.0, 120.0, 150.0, 200.0, 250.0, 300.0, 400.0, 500.0, 590.0,
        ] {
            let t = track(&periodic_vowel(f0, sr, 0.6, &VOWEL_A), sr);
            let (voiced, _, worst) = score(&t, 0.05, 0.55, |_| f0);
            assert!(voiced >= 0.98, "{f0} Hz at {sr}: voiced {voiced}");
            assert!(worst < 2.5, "{f0} Hz at {sr}: worst {worst} cents");
        }
    }
}

#[test]
fn telephone_rate_tracks_voices() {
    for f0 in log_spaced(78.0, 580.0, 120) {
        let t = track(&periodic_vowel(f0, 8000, 0.4, &VOWEL_A), 8000);
        let (voiced, _, worst) = score(&t, 0.05, 0.35, |_| f0);
        assert!(voiced >= 0.98, "{f0} Hz: voiced {voiced}");
        assert!(worst < 2.5, "{f0} Hz: worst {worst} cents");
    }
}

#[test]
fn missing_fundamental_is_tracked_at_the_fundamental() {
    let sr = 44100;
    for f0 in [100.0, 150.0, 200.0] {
        let phase = glottal_phase(&vec![1.0 / f0; 160], sr as f64, sr as usize);
        let full = harmonic_source(&phase, f0, sr as f64, -6.0, None);
        // Remove the first harmonic exactly: its weight in the source is 1.
        let src: Vec<f64> = full
            .iter()
            .zip(&phase)
            .map(|(v, p)| v - (TAU * p).cos())
            .collect();
        assert!(rms(&src) < rms(&full));
        let x = scale_to_peak(&filter_vowel(&src, &VOWEL_A, sr as f64), 0.5);
        let (voiced, _, worst) = score(&track(&x, sr), 0.05, 0.95, |_| f0);
        assert!(voiced >= 0.98, "{f0} Hz: voiced {voiced}");
        assert!(worst < 1.0, "{f0} Hz: worst {worst} cents");
    }
}

#[test]
fn additive_noise_degrades_gracefully() {
    let sr = 44100;
    for f0 in [110.0, 220.0] {
        let x = periodic_vowel(f0, sr, 1.5, &VOWEL_A);
        for (snr, max_median, max_worst) in [(30.0, 0.5, 2.0), (20.0, 1.5, 6.0), (10.0, 5.0, 25.0)]
        {
            let t = track(&add_noise(&x, snr, 7), sr);
            let (voiced, med, worst) = score(&t, 0.05, 1.45, |_| f0);
            assert!(voiced >= 0.97, "{f0} Hz at {snr} dB: voiced {voiced}");
            assert!(med < max_median, "{f0} Hz at {snr} dB: median {med} cents");
            assert!(
                worst < max_worst,
                "{f0} Hz at {snr} dB: worst {worst} cents"
            );
        }
    }
}

fn contour_vowel(f0: &dyn Fn(f64) -> f64, f0_max: f64, sr: u32, dur_s: f64) -> Vec<f64> {
    let n = (sr as f64 * dur_s) as usize;
    let src = harmonic_source(
        &contour_phase(f0, sr as f64, n),
        f0_max,
        sr as f64,
        -6.0,
        None,
    );
    scale_to_peak(&filter_vowel(&src, &VOWEL_A, sr as f64), 0.5)
}

type Contour = Box<dyn Fn(f64) -> f64>;

#[test]
fn glides_and_vibrato_are_followed_without_octave_errors() {
    let contours: [(&str, Contour, f64); 4] = [
        ("rise 100-300", Box::new(|t| 100.0 + 200.0 * t / 1.5), 300.0),
        (
            "rise 80-480",
            Box::new(|t| 80.0 * 6f64.powf(t / 1.5)),
            480.0,
        ),
        (
            "fall 400-120",
            Box::new(|t| 400.0 * 0.3f64.powf(t / 1.5)),
            400.0,
        ),
        (
            "vibrato 200 +-6%",
            Box::new(|t| 200.0 * (1.0 + 0.06 * (TAU * 5.5 * t).sin())),
            212.0,
        ),
    ];
    for sr in [16000, 44100] {
        for (name, f0, f0_max) in &contours {
            let t = track(&contour_vowel(f0.as_ref(), *f0_max, sr, 1.5), sr);
            let (voiced, _, worst) = score(&t, 0.05, 1.45, f0.as_ref());
            assert!(voiced >= 0.98, "{name} at {sr}: voiced {voiced}");
            assert!(worst < 10.0, "{name} at {sr}: worst {worst} cents");
        }
    }
}

/// Median of (time where the truth equals the estimate) minus (frame time) on
/// a linear glide, unfiltered to avoid group delay.
fn glide_time_offset_ms(f0_min: f64) -> f64 {
    let sr = 44100;
    let (a, b, dur) = (100.0, 300.0, 1.5);
    let n = (sr as f64 * dur) as usize;
    let f0 = |t: f64| a + (b - a) * t / dur;
    let src = harmonic_source(&contour_phase(f0, sr as f64, n), b, sr as f64, -6.0, None);
    let t = track_f0(&scale_to_peak(&src, 0.5), sr, &with_range(f0_min, 600.0));
    let offsets: Vec<f64> = frames_in(&t, 0.1, dur - 0.1)
        .iter()
        .filter(|(_, f)| *f > 0.0)
        .map(|(time, f)| ((f - a) / (b - a) * dur - time) * 1000.0)
        .collect();
    median(&offsets)
}

#[test]
fn frame_times_label_the_analysed_signal() {
    for f0_min in [50.0, 75.0, 150.0] {
        let offset = glide_time_offset_ms(f0_min);
        assert!(
            offset.abs() < 1.0,
            "floor {f0_min} Hz: offset {offset:.2} ms"
        );
    }
}

#[test]
fn voicing_follows_a_vowel_between_silences() {
    for sr in [16000, 44100] {
        for f0 in [100.0, 200.0, 300.0] {
            let mut x = vec![0.0; (1.2 * sr as f64) as usize];
            let v = periodic_vowel(f0, sr, 0.6, &VOWEL_A);
            let at = (0.3 * sr as f64) as usize;
            x[at..at + v.len()].copy_from_slice(&v);
            let t = track(&x, sr);
            let voiced: Vec<f64> = frames_in(&t, 0.0, 1.2)
                .iter()
                .filter(|(_, f)| *f > 0.0)
                .map(|(time, _)| *time)
                .collect();
            let (on, off) = (voiced[0], voiced[voiced.len() - 1]);
            // Within one frame step of the vowel's edges.
            assert!((on - 0.3).abs() < 0.01, "{f0} Hz at {sr}: onset {on}");
            assert!((off - 0.9).abs() < 0.01, "{f0} Hz at {sr}: offset {off}");
            // No gaps inside the vowel and no voicing in the silences.
            let worst = score(&t, on + 0.03, off - 0.03, |_| f0).2;
            assert_eq!(
                voiced.len(),
                frames_in(&t, on, off).len(),
                "{f0} Hz at {sr}: gap"
            );
            assert!(worst < 2.5, "{f0} Hz at {sr}: worst {worst} cents");
        }
    }
}

#[test]
fn gain_and_polarity_leave_the_track_unchanged() {
    let sr = 44100;
    let x = add_noise(&periodic_vowel(140.0, sr, 0.8, &VOWEL_A), 20.0, 3);
    let base = track(&x, sr);
    for gain in [1e-3, 0.1, 1.9] {
        let scaled: Vec<f64> = x.iter().map(|v| v * gain).collect();
        let t = track(&scaled, sr);
        assert_eq!(t.times_s, base.times_s);
        for (a, b) in t.f0_hz.iter().zip(&base.f0_hz) {
            assert_eq!(*a > 0.0, *b > 0.0, "gain {gain}: voicing changed");
            assert!((a - b).abs() < 1e-6, "gain {gain}: {a} vs {b}");
        }
    }
    let inverted: Vec<f64> = x.iter().map(|v| -v).collect();
    assert_eq!(track(&inverted, sr).f0_hz, base.f0_hz);
}

#[test]
fn leading_silence_shifts_frames_without_changing_them() {
    let sr = 44100;
    let x = add_noise(&periodic_vowel(140.0, sr, 0.8, &VOWEL_A), 20.0, 3);
    let base = track(&x, sr);
    let hop = 441;
    for k in [1usize, 10] {
        let mut shifted = vec![0.0; k * hop];
        shifted.extend_from_slice(&x);
        let t = track(&shifted, sr);
        assert_eq!(t.f0_hz.len(), base.f0_hz.len() + k);
        for i in 0..base.f0_hz.len() {
            assert!(
                (t.times_s[i + k] - base.times_s[i] - (k * hop) as f64 / sr as f64).abs() < 1e-9
            );
            assert!(
                (t.f0_hz[i + k] - base.f0_hz[i]).abs() < 1e-9,
                "frame {i} after {k} hops"
            );
        }
    }
}

#[test]
fn sample_rate_does_not_change_the_estimate() {
    for f0 in [97.0, 183.0, 311.0] {
        let medians: Vec<f64> = [16000, 22050, 44100, 48000]
            .iter()
            .map(|&sr| {
                let t = track(&periodic_vowel(f0, sr, 0.6, &VOWEL_A), sr);
                let v: Vec<f64> = frames_in(&t, 0.05, 0.55)
                    .iter()
                    .map(|p| p.1)
                    .filter(|f| *f > 0.0)
                    .collect();
                median(&v)
            })
            .collect();
        for m in &medians {
            assert!(cents(*m, f0).abs() < 1.0, "{f0} Hz: medians {medians:?}");
        }
    }
}

#[test]
fn finer_time_step_keeps_coinciding_frames() {
    let sr = 16000;
    let x = periodic_vowel(170.0, sr, 0.8, &VOWEL_A);
    let coarse = track(&x, sr);
    let fine = track_f0(
        &x,
        sr,
        &F0Params {
            time_step_s: 0.005,
            ..Default::default()
        },
    );
    assert_eq!(fine.f0_hz.len(), 2 * coarse.f0_hz.len() - 1);
    for (i, (t, f)) in coarse.times_s.iter().zip(&coarse.f0_hz).enumerate() {
        assert!((fine.times_s[2 * i] - t).abs() < 1e-12);
        assert!((fine.f0_hz[2 * i] - f).abs() < 0.01, "frame {i}");
    }
}

#[test]
fn candidates_stay_inside_the_search_range() {
    let sr = 22050;
    let x = add_noise(&periodic_vowel(130.0, sr, 0.8, &VOWEL_A), 10.0, 9);
    for (lo, hi) in [(75.0, 600.0), (100.0, 300.0), (60.0, 1000.0)] {
        let c = track_f0_candidates(&x, sr, &with_range(lo, hi));
        for (f, cands) in c.f0_hz.iter().zip(&c.candidates_hz) {
            assert!(cands.len() <= MAX_VOICED_CANDIDATES);
            assert!(
                cands.iter().all(|c| *c >= lo && *c <= hi),
                "{cands:?} outside [{lo}, {hi}]"
            );
            assert!(*f == 0.0 || (*f >= lo && *f <= hi));
        }
    }
}

#[test]
fn f0_below_the_floor_is_not_the_floor() {
    // Below the floor no value in the range is correct, the floor included.
    // Vowels are left out: Praat too reads one at 10/9 F0 when a harmonic sits
    // on F1.
    for sr in [11025, 16000, 22050, 44100, 48000] {
        for f0 in [62.0, 66.0, 70.0, 74.0] {
            let n = (sr as f64 * 0.6) as usize;
            let phase = glottal_phase(&[1.0 / f0; 60], sr as f64, n);
            let source = harmonic_source(&phase, f0, sr as f64, -6.0, None);
            for x in [sine(f0, 0.5, sr, 0.6), scale_to_peak(&source, 0.5)] {
                for (time, f) in frames_in(&track(&x, sr), 0.05, 0.55) {
                    assert!(
                        f == 0.0 || cents(f, 75.0).abs() > 1.0,
                        "{f0} Hz at {sr}: {f} Hz at {time}"
                    );
                }
            }
        }
    }
}

#[test]
fn f0_at_the_edges_of_the_range_is_tracked() {
    for (lo, hi) in [(75.0, 600.0), (50.0, 300.0), (100.0, 1000.0)] {
        for sr in [8000, 11025, 16000, 22050, 44100, 48000] {
            for f0 in [lo, hi] {
                if f0 > 0.45 * sr as f64 {
                    continue;
                }
                let t = track_f0(&sine(f0, 0.5, sr, 0.6), sr, &with_range(lo, hi));
                let (voiced, _, worst) = score(&t, 0.1, 0.5, |_| f0);
                assert!(
                    voiced >= 0.98 && worst < 1.0,
                    "{f0} Hz in {lo}-{hi} at {sr}: voiced {voiced}, worst {worst} cents"
                );
            }
        }
    }
}

fn log_spaced(lo: f64, hi: f64, n: usize) -> Vec<f64> {
    (0..n)
        .map(|i| lo * (hi / lo).powf(i as f64 / (n - 1) as f64))
        .collect()
}

/// F0 values in `f0s` whose interior frames are not tracked: fewer than 95%
/// voiced or a median error of 2 cents or more.
fn mistracked(sr: u32, f0s: &[f64], params: &F0Params) -> Vec<(f64, f64)> {
    f0s.iter()
        .enumerate()
        .filter_map(|(i, &f0)| {
            // Neither level nor noise should matter.
            let gain = [1.0, 0.03, 1e-3][i % 3];
            let x: Vec<f64> = add_noise(&periodic_vowel(f0, sr, 0.4, &VOWEL_A), 40.0, i as u64)
                .iter()
                .map(|v| v * gain)
                .collect();
            let frames = frames_in(&track_f0(&x, sr, params), 0.05, 0.35);
            let voiced: Vec<f64> = frames.iter().map(|p| p.1).filter(|f| *f > 0.0).collect();
            let n = frames.len();
            let got = if voiced.is_empty() {
                0.0
            } else {
                median(&voiced)
            };
            (voiced.len() * 100 < 95 * n || cents(got, f0).abs() >= 2.0).then_some((f0, got))
        })
        .collect()
}

#[test]
fn fine_f0_sweep_is_tracked_at_wideband_rates() {
    let f0s = log_spaced(80.0, 450.0, 120);
    for sr in [22050, 44100, 48000] {
        let bad = mistracked(sr, &f0s, &F0Params::default());
        assert!(bad.is_empty(), "{sr} Hz: (truth, median) {bad:?}");
    }
}

#[test]
fn strictly_periodic_voices_are_not_halved() {
    let cases = [
        (8000, 600.0, log_spaced(150.0, 580.0, 60)),
        (11025, 600.0, log_spaced(150.0, 580.0, 60)),
        (16000, 600.0, log_spaced(150.0, 580.0, 60)),
        (22050, 1000.0, log_spaced(450.0, 950.0, 40)),
        (44100, 600.0, log_spaced(450.0, 580.0, 30)),
    ];
    for (sr, f0_max, f0s) in cases {
        let bad = mistracked(sr, &f0s, &with_range(75.0, f0_max));
        assert!(
            bad.is_empty(),
            "{sr} Hz: {} of {} mistracked, (truth, median) {bad:?}",
            bad.len(),
            f0s.len()
        );
    }
}

#[test]
fn onset_octave_errors_do_not_persist() {
    // At 8 kHz the onset transient makes the true candidate fifth cheapest in
    // the first frame.
    for f0 in log_spaced(480.0, 500.0, 40) {
        let t = track(&periodic_vowel(f0, 8000, 0.4, &VOWEL_A), 8000);
        let (voiced, _, worst) = score(&t, 0.05, 0.35, |_| f0);
        assert!(
            voiced >= 0.98 && worst < 50.0,
            "{f0} Hz: voiced {voiced}, worst {worst} cents"
        );
    }
}

/// The middle `dur_s` of a longer vowel whose cycles alternate by
/// `1 +- alternation`.
fn cut_alternating_vowel(sr: u32, f0: f64, alternation: f64, dur_s: f64) -> Vec<f64> {
    let (rate, long) = (sr as f64, dur_s + 0.4);
    let cycles = (long * f0) as usize + 2;
    let amps: Vec<f64> = (0..cycles)
        .map(|k| {
            1.0 + if k % 2 == 0 {
                alternation
            } else {
                -alternation
            }
        })
        .collect();
    let phase = glottal_phase(&vec![1.0 / f0; cycles], rate, (rate * long) as usize);
    let x = filter_vowel(
        &harmonic_source(&phase, f0, rate, -6.0, Some(&amps)),
        &VOWEL_A,
        rate,
    );
    let from = (0.2 * rate) as usize;
    scale_to_peak(&x[from..from + (rate * dur_s) as usize], 0.5)
}

#[test]
fn the_octave_rule_reaches_the_ends_of_a_recording() {
    for sr in [16000, 44100] {
        for f0 in [180.0, 220.0, 300.0] {
            let t = track(&cut_alternating_vowel(sr, f0, 0.1, 0.6), sr);
            for (time, f) in t.times_s.iter().zip(&t.f0_hz) {
                assert!(
                    cents(*f, f0).abs() < 50.0,
                    "{f0} Hz at {sr}: {f:.1} Hz at {time:.3} s"
                );
            }
        }
    }
}

#[test]
fn octave_rule_keeps_doubled_voices_doubled() {
    // Alternation by 40% makes the long period the path's throughout.
    for sr in [16000, 44100] {
        for f0 in [180.0, 220.0, 300.0] {
            let t = track(&cut_alternating_vowel(sr, f0, 0.4, 0.6), sr);
            for (time, f) in t.times_s.iter().zip(&t.f0_hz) {
                assert!(
                    cents(*f, f0 / 2.0).abs() < 50.0,
                    "{f0} Hz at {sr}: {f:.1} Hz at {time:.3} s"
                );
            }
        }
    }
}

#[test]
fn octave_rule_raises_no_frames_at_the_ends() {
    for sr in [16000, 44100] {
        for k in 0..24 {
            let f0 = 80.0 * 1.06f64.powi(k);
            for x in [
                cut_alternating_vowel(sr, f0, 0.0, 0.3),
                periodic_vowel(f0, sr, 0.3, &VOWEL_A),
            ] {
                let t = track(&x, sr);
                for (time, f) in t.times_s.iter().zip(&t.f0_hz) {
                    assert!(
                        *f < 1.5 * f0,
                        "{f0:.1} Hz at {sr}: {f:.1} Hz at {time:.3} s"
                    );
                }
            }
        }
    }
}

#[test]
fn wide_search_ranges_keep_the_true_candidate() {
    // More than eight multiples of the period fit below the floor's.
    for (lo, hi) in [(30.0, 500.0), (50.0, 600.0)] {
        for f0 in log_spaced(300.0, 0.97 * hi, 40) {
            let t = track_f0(
                &periodic_vowel(f0, 8000, 0.4, &VOWEL_A),
                8000,
                &with_range(lo, hi),
            );
            let (voiced, _, worst) = score(&t, 0.05, 0.35, |_| f0);
            assert!(
                voiced >= 0.98 && worst < 50.0,
                "{f0:.1} Hz in {lo} to {hi} Hz: voiced {voiced}, worst {worst} cents"
            );
        }
    }
}
