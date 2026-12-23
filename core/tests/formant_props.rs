//! Formant tracking through the public API: resampler accuracy, frame grids
//! and the choice of candidates in each frame.

use openphon_core::formant::{
    FormantParams, FormantTrack, MAX_BANDWIDTH_HZ, resample, track_formants,
};
use proptest::prelude::*;
use proptest::test_runner::RngSeed;
use std::f64::consts::PI;

fn config(cases: u32) -> ProptestConfig {
    ProptestConfig {
        cases,
        rng_seed: RngSeed::Fixed(0x0f70_656e_666f_720b),
        failure_persistence: None,
        ..ProptestConfig::default()
    }
}

/// Impulse train through second-order resonators (frequency, bandwidth).
fn vowel(f0: f64, formants: &[(f64, f64)], sr: f64, dur_s: f64) -> Vec<f64> {
    let n = (sr * dur_s) as usize;
    let period = (sr / f0).round() as usize;
    let mut x: Vec<f64> = (0..n)
        .map(|i| if i % period == 0 { 1.0 } else { 0.0 })
        .collect();
    for &(freq, bw) in formants {
        let r = (-PI * bw / sr).exp();
        let (b1, b2) = (2.0 * r * (2.0 * PI * freq / sr).cos(), -r * r);
        let mut y = vec![0.0f64; n];
        for i in 0..n {
            y[i] = x[i]
                + if i >= 1 { b1 * y[i - 1] } else { 0.0 }
                + if i >= 2 { b2 * y[i - 2] } else { 0.0 };
        }
        x = y;
    }
    let peak = x.iter().fold(0.0f64, |m, v| m.max(v.abs()));
    x.iter().map(|v| v / peak * 0.3).collect()
}

fn noise(seed: u64, n: usize) -> Vec<f64> {
    let mut state = seed;
    (0..n)
        .map(|_| {
            state = state
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            (state >> 11) as f64 / (1u64 << 53) as f64 * 2.0 - 1.0
        })
        .collect()
}

fn check_frames(t: &FormantTrack, p: &FormantParams) -> Result<(), String> {
    for f in &t.frames {
        let ok = f.time_s.is_finite()
            && f.formants_hz.len() == f.bandwidths_hz.len()
            && f.formants_hz.len() <= p.max_formants
            && f.formants_hz.windows(2).all(|w| w[0] <= w[1])
            && f.formants_hz
                .iter()
                .all(|&x| x.is_finite() && x > 50.0 && x < p.ceiling_hz)
            && f.bandwidths_hz
                .iter()
                .all(|&b| b.is_finite() && b >= 0.0 && b <= p.max_bandwidth_hz);
        if !ok {
            return Err(format!(
                "{:?} {:?} at {}",
                f.formants_hz, f.bandwidths_hz, f.time_s
            ));
        }
    }
    Ok(())
}

proptest! {
    #![proptest_config(config(48))]

    #[test]
    fn resampled_sine_matches_the_analytic_sine_at_output_times(
        // 16000.4 and 11000.4 Hz round to a ratio that fits the table, but
        // must be resampled at the true one.
        sr_in in prop::sample::select(vec![8000.0f64, 11025.0, 16000.0, 22050.0, 44100.0, 48000.0, 44101.0, 32000.5, 16000.4]),
        ceiling in prop::sample::select(vec![4000.0f64, 5000.0, 5500.0, 5000.3, 5500.2]),
        rel in 0.05..0.6f64,
        phase in 0.0..(2.0 * PI),
    ) {
        // Tones up to 0.6 of the cutoff, away from the edges. The kernels'
        // DTFT departs from 1 by under 1.6e-4 there: 1e-3 leaves a margin.
        let sr_out = 2.0 * ceiling;
        let f = rel * 0.95 * sr_in.min(sr_out) / 2.0;
        let n_in = (0.15 * sr_in) as usize;
        let x: Vec<f64> = (0..n_in).map(|i| (2.0 * PI * f * i as f64 / sr_in + phase).sin()).collect();
        let y = resample(&x, sr_in, sr_out);
        prop_assert_eq!(y.len(), (n_in as f64 * sr_out / sr_in).floor() as usize);
        let reach = if sr_out < sr_in { 0.01 * sr_out } else { 40.0 * sr_out / sr_in };
        let margin = reach.ceil() as usize + 5;
        for k in margin..y.len() - margin {
            let want = (2.0 * PI * f * k as f64 / sr_out + phase).sin();
            prop_assert!((y[k] - want).abs() < 1e-3, "sample {}: {} vs {} ({} -> {} Hz, f {})", k, y[k], want, sr_in, sr_out, f);
        }
    }

    #[test]
    fn downsampling_rejects_aliases_by_60_db(
        sr_in in prop::sample::select(vec![22050.0f64, 44100.0, 48000.0, 96000.0, 44101.0]),
        rel in 0.0..1.0f64,
    ) {
        // Tones past 0.56 * sr_out fold into the band. The kernel's DTFT is
        // below -74 dB there; -60 dB leaves 14 dB.
        let sr_out = 11000.0;
        let lo = 0.56 * sr_out;
        let hi = 0.45 * sr_in;
        let f = lo + rel * (hi - lo);
        let x: Vec<f64> = (0..(0.1 * sr_in) as usize).map(|i| (2.0 * PI * f * i as f64 / sr_in).sin()).collect();
        let y = resample(&x, sr_in, sr_out);
        let mid = &y[100..y.len() - 100];
        let rms = (mid.iter().map(|v| v * v).sum::<f64>() / mid.len() as f64).sqrt();
        prop_assert!(rms < 1e-3 * std::f64::consts::FRAC_1_SQRT_2, "{} Hz at {}: rms {}", f, sr_in, rms);
    }

    #[test]
    fn frames_obey_the_selection_contract(
        kind in 0u8..4,
        seed in any::<u64>(),
        sr in prop::sample::select(vec![11000u32, 16000, 44100]),
        f0 in 80.0..400.0f64,
        f1 in 250.0..900.0f64,
        f2 in 900.0..2500.0f64,
        max_formants in 1usize..7,
        ceiling in prop::sample::select(vec![4000.0f64, 5000.0, 5500.0]),
        max_bw in prop::sample::select(vec![100.0f64, 400.0, f64::INFINITY]),
        step in prop::sample::select(vec![0.005f64, 0.01]),
    ) {
        let n = sr as usize / 5;
        let s = match kind {
            0 => vowel(f0, &[(f1, 60.0), (f2, 90.0), (2800.0, 150.0)], sr as f64, 0.2),
            1 => noise(seed, n),
            2 => vowel(f0, &[(f1, 60.0), (f2, 90.0)], sr as f64, 0.2).iter().map(|v| (v * 20.0).clamp(-0.5, 0.5)).collect(),
            _ => noise(seed, n).iter().map(|v| v * 1e-9 + 0.25).collect(),
        };
        let p = FormantParams {
            time_step_s: step,
            max_formants,
            ceiling_hz: ceiling,
            max_bandwidth_hz: max_bw,
            ..Default::default()
        };
        let t = track_formants(&s, sr, &p);
        prop_assert!(!t.frames.is_empty());
        let r = check_frames(&t, &p);
        prop_assert!(r.is_ok(), "{:?}", r);
    }
}

proptest! {
    #![proptest_config(config(64))]

    #[test]
    fn praat_grid_is_centred_and_fills_the_file(
        n in 1usize..30000,
        sr in prop::sample::select(vec![8000u32, 11025, 16000, 44100, 48000, 96000]),
        ceiling in 3000.0f64..9000.0,
        window in 0.003f64..0.08,
        step in prop_oneof![Just(0.0), 0.0005f64..0.03, 0.03f64..3.0],
    ) {
        let p = FormantParams {
            time_step_s: step,
            max_formants: 3,
            ceiling_hz: ceiling,
            window_s: window,
            praat_grid: true,
            ..Default::default()
        };
        let t = track_formants(&vec![0.0; n], sr, &p);
        let duration = n as f64 / sr as f64;
        let period = 0.5 / ceiling;
        if duration < 0.5 * period {
            prop_assert!(t.frames.is_empty());
            return Ok(());
        }
        prop_assert!(!t.frames.is_empty());
        let step = if step > 0.0 { step } else { window / 4.0 };
        for w in t.frames.windows(2) {
            prop_assert!((w[1].time_s - w[0].time_s - step).abs() < 1e-9);
        }
        let middle = 0.5 * (t.frames[0].time_s + t.frames[t.frames.len() - 1].time_s);
        let margin = duration - 2.0 * window - (t.frames.len() - 1) as f64 * step;
        if margin < -period {
            prop_assert_eq!(t.frames.len(), 1);
            prop_assert!((middle - 0.5 * (duration + period)).abs() < 1e-9);
        } else if margin > period {
            prop_assert!((middle - 0.5 * duration).abs() < 1e-9);
            prop_assert!(margin < step + period);
        }
    }
}

#[test]
fn default_grid_start_and_step() {
    // At 11 kHz: 550-sample physical window, hop round(0.0137 * 11000) = 151.
    let p = FormantParams {
        time_step_s: 0.0137,
        ..Default::default()
    };
    let s = noise(1, 11000);
    let t = track_formants(&s, 11000, &p);
    assert_eq!(t.frames.len(), (11000 - 550) / 151 + 1);
    for (k, f) in t.frames.iter().enumerate() {
        assert!((f.time_s - (275 + 151 * k) as f64 / 11000.0).abs() < 1e-12);
    }
}

#[test]
fn wide_resonances_are_rejected_and_the_survivors_renumbered() {
    // F2 has a bandwidth of 900 Hz, above the 400 Hz limit: the 2600 Hz
    // resonance takes its slot.
    let s = vowel(
        120.0,
        &[(700.0, 60.0), (1300.0, 900.0), (2600.0, 80.0)],
        11000.0,
        0.4,
    );
    let p = FormantParams {
        max_bandwidth_hz: MAX_BANDWIDTH_HZ,
        ..Default::default()
    };
    let t = track_formants(&s, 11000, &p);
    let interior: Vec<_> = t
        .frames
        .iter()
        .filter(|f| (0.1..0.3).contains(&f.time_s))
        .collect();
    assert!(!interior.is_empty());
    for f in interior {
        assert!(f.bandwidths_hz.iter().all(|&b| b <= 400.0));
        assert!(
            !f.formants_hz.iter().any(|x| (1100.0..1500.0).contains(x)),
            "{:?}",
            f.formants_hz
        );
        assert!(
            (f.formants_hz[0] - 700.0).abs() < 50.0,
            "{:?}",
            f.formants_hz
        );
        assert!(
            (f.formants_hz[1] - 2600.0).abs() < 75.0,
            "{:?}",
            f.formants_hz
        );
    }
}

#[test]
fn poles_within_50_hz_of_the_ceiling_are_dropped() {
    // Poles are kept below ceiling - 50 Hz: a narrow resonance at 5475 Hz is
    // not reported.
    let s = vowel(
        120.0,
        &[(700.0, 60.0), (1200.0, 80.0), (5475.0, 40.0)],
        11000.0,
        0.3,
    );
    let t = track_formants(&s, 11000, &FormantParams::default());
    assert!(
        t.frames
            .iter()
            .all(|f| f.formants_hz.iter().all(|&x| x < 5450.0))
    );
}

#[test]
fn leading_silence_shifts_frames_without_changing_them() {
    // 1100 zeros are ten hops at the 11 kHz analysis rate: frame k + 10 holds
    // frame k's samples plus a constant, which centring removes.
    let s = vowel(
        120.0,
        &[(700.0, 60.0), (1200.0, 80.0), (2600.0, 120.0)],
        11000.0,
        0.3,
    );
    let mut padded = vec![0.0; 1100];
    padded.extend_from_slice(&s);
    let p = FormantParams::default();
    let a = track_formants(&s, 11000, &p);
    let b = track_formants(&padded, 11000, &p);
    assert_eq!(b.frames.len(), a.frames.len() + 10);
    for (fa, fb) in a.frames.iter().zip(&b.frames[10..]).skip(1) {
        assert!((fb.time_s - fa.time_s - 0.1).abs() < 1e-12);
        assert_eq!(
            fa.formants_hz.len(),
            fb.formants_hz.len(),
            "at {}",
            fa.time_s
        );
        assert!(fa.formants_hz.len() >= 3);
        for (x, y) in fa.formants_hz.iter().zip(&fb.formants_hz) {
            assert!((x - y).abs() < 1e-6, "{x} vs {y} at {}", fa.time_s);
        }
    }
}

#[test]
fn poles_are_dropped_for_their_bandwidth_only_when_asked() {
    // The second resonance is far wider than the filter's limit.
    let s = vowel(
        110.0,
        &[(600.0, 70.0), (1500.0, 800.0), (2600.0, 120.0)],
        11000.0,
        0.3,
    );
    let track = |max_bandwidth_hz| {
        track_formants(
            &s,
            11000,
            &FormantParams {
                max_bandwidth_hz,
                ..Default::default()
            },
        )
    };
    let default = track_formants(&s, 11000, &FormantParams::default());
    let every_pole = track(f64::INFINITY);
    let filtered = track(MAX_BANDWIDTH_HZ);
    let mut dropped = 0;
    for ((d, all), f) in default
        .frames
        .iter()
        .zip(&every_pole.frames)
        .zip(&filtered.frames)
    {
        assert_eq!(d.formants_hz, all.formants_hz);
        assert_eq!(d.bandwidths_hz, all.bandwidths_hz);
        let narrow: Vec<f64> = (all.formants_hz.iter().zip(&all.bandwidths_hz))
            .filter(|(_, b)| **b <= 400.0)
            .map(|(hz, _)| *hz)
            .collect();
        assert_eq!(f.formants_hz, narrow);
        dropped += all.formants_hz.len() - narrow.len();
    }
    assert!(dropped > default.frames.len() / 2, "{dropped} poles dropped");
}
