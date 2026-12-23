//! Intensity contour against analytic levels and known level changes.

mod common;

use common::*;
use openphon_core::intensity::{IntensityParams, IntensityTrack, compute};

fn intensity(x: &[f64], sr: u32, min_pitch_hz: f64) -> IntensityTrack {
    compute(
        x,
        sr,
        &IntensityParams {
            min_pitch_hz,
            ..Default::default()
        },
    )
}

fn sine_db(amp: f64) -> f64 {
    20.0 * (amp / 2f64.sqrt() / 2e-5).log10()
}

#[test]
fn sine_levels_match_the_analytic_value_on_every_frame() {
    for sr in [16000, 44100] {
        for freq in [120.0, 1000.0, 5000.0] {
            for amp in [1.0, 0.5, 0.01] {
                let t = intensity(&sine(freq, amp, sr, 0.5), sr, 100.0);
                for db in &t.db {
                    assert!(
                        (db - sine_db(amp)).abs() < 0.05,
                        "{freq} Hz x{amp} at {sr}: {db}"
                    );
                }
            }
        }
    }
}

#[test]
fn white_noise_reads_its_rms_level() {
    let sr = 44100;
    let x: Vec<f64> = white_noise(sr as usize, 1)
        .iter()
        .map(|v| 0.1 * v)
        .collect();
    let t = intensity(&x, sr, 100.0);
    let truth = 20.0 * (rms(&x) / 2e-5).log10();
    assert!(
        (median(&t.db) - truth).abs() < 0.1,
        "{} vs {truth}",
        median(&t.db)
    );
}

#[test]
fn gain_shifts_every_frame_by_twenty_log_gain() {
    let sr = 22050;
    let x = add_noise(&periodic_vowel(130.0, sr, 0.6, &VOWEL_A), 20.0, 2);
    let base = intensity(&x, sr, 100.0);
    for gain in [1e-3, 0.1, 1.9] {
        let y: Vec<f64> = x.iter().map(|v| v * gain).collect();
        let t = intensity(&y, sr, 100.0);
        for (a, b) in t.db.iter().zip(&base.db) {
            assert!((a - b - 20.0 * gain.log10()).abs() < 1e-9);
        }
    }
}

/// Time at which the contour first rises through `level`, interpolated.
fn rising_crossing(t: &IntensityTrack, level: f64) -> f64 {
    let i = (1..t.db.len())
        .find(|&i| t.db[i - 1] < level && t.db[i] >= level)
        .unwrap();
    let (t0, t1, d0, d1) = (t.times_s[i - 1], t.times_s[i], t.db[i - 1], t.db[i]);
    t0 + (level - d0) / (d1 - d0) * (t1 - t0)
}

#[test]
fn level_steps_are_placed_at_the_frame_centre() {
    // A symmetric window centred on a step from silence holds half the
    // final power: 3 dB below the plateau.
    for sr in [16000, 44100] {
        for min_pitch in [75.0, 100.0, 200.0] {
            let mut x = vec![0.0; sr as usize / 2];
            x.extend(sine(1000.0, 0.5, sr, 0.5));
            // A 1 ms step keeps the interpolation between frames negligible.
            let p = IntensityParams {
                min_pitch_hz: min_pitch,
                time_step_s: 0.001,
            };
            let t = compute(&x, sr, &p);
            let at = rising_crossing(&t, sine_db(0.5) - 10.0 * 2f64.log10());
            assert!(
                (at - 0.5).abs() < 1.5e-3,
                "{min_pitch} Hz floor at {sr}: {at}"
            );
        }
    }
}

#[test]
fn voice_ripple_is_smoothed_above_the_minimum_pitch() {
    let sr = 44100;
    for (f0, min_pitch) in [(100.0, 100.0), (150.0, 100.0), (100.0, 75.0), (80.0, 75.0)] {
        let t = intensity(&periodic_vowel(f0, sr, 1.0, &VOWEL_A), sr, min_pitch);
        let steady = &t.db[5..t.db.len() - 5];
        let m = mean(steady);
        let sd = (steady.iter().map(|v| (v - m).powi(2)).sum::<f64>() / steady.len() as f64).sqrt();
        assert!(sd < 0.05, "{f0} Hz with floor {min_pitch}: sd {sd} dB");
    }
}

#[test]
fn frames_are_centred_and_evenly_spaced() {
    for sr in [16000u32, 44100] {
        for min_pitch in [50.0, 100.0] {
            let n = sr as usize;
            let t = intensity(&vec![0.1; n], sr, min_pitch);
            let win = (3.2 / min_pitch * sr as f64).round() as usize;
            let hop = (0.01 * sr as f64).round() as usize;
            assert_eq!(t.db.len(), (n - win) / hop + 1);
            assert!((t.times_s[0] - (win / 2) as f64 / sr as f64).abs() < 1e-12);
            for w in t.times_s.windows(2) {
                assert!((w[1] - w[0] - hop as f64 / sr as f64).abs() < 1e-12);
            }
        }
    }
}

#[test]
fn sample_rate_does_not_change_levels() {
    let levels: Vec<f64> = [8000, 16000, 22050, 44100, 48000]
        .iter()
        .map(|&sr| median(&intensity(&sine(440.0, 0.3, sr, 0.5), sr, 100.0).db))
        .collect();
    for l in &levels {
        assert!((l - sine_db(0.3)).abs() < 0.01, "{levels:?}");
    }
}
