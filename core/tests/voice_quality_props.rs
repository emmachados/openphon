//! Voice report on impulses of known position and height under a constant F0
//! track. Each pulse is the only peak in its search window, and jitter and
//! shimmer follow from their definitions.

use openphon_core::pitch::{F0Params, F0Track};
use openphon_core::voice_quality::{analyze, analyze_with_track};
use proptest::prelude::*;
use proptest::test_runner::RngSeed;
use std::f64::consts::PI;

fn config(cases: u32) -> ProptestConfig {
    ProptestConfig {
        cases,
        rng_seed: RngSeed::Fixed(0x0f70_656e_766f_6908),
        failure_persistence: None,
        ..ProptestConfig::default()
    }
}

const SR: u32 = 44100;

/// Impulses at `positions` with `heights`, ending a mean period after the
/// last. Correlation windows reach half a period to either side of a pulse.
fn impulses(positions: &[usize], heights: &[f64], mean_period: usize) -> Vec<f64> {
    let mut s = vec![0.0; positions.last().unwrap() + mean_period];
    for (&p, &h) in positions.iter().zip(heights) {
        s[p] = h;
    }
    s
}

fn constant_track(f0: f64, len: usize) -> F0Track {
    let n = len / 441 + 2;
    F0Track {
        times_s: (0..n).map(|k| k as f64 * 0.01).collect(),
        f0_hz: vec![f0; n],
    }
}

fn local_perturbation(values: &[f64]) -> f64 {
    let diffs: f64 = values.windows(2).map(|w| (w[1] - w[0]).abs()).sum();
    let mean_diff = diffs / (values.len() - 1) as f64;
    mean_diff / (values.iter().sum::<f64>() / values.len() as f64)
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

/// HNR tests run at 16 kHz: the autocorrelation is O(window x lags).
const SR_HNR: u32 = 16000;

proptest! {
    #![proptest_config(config(24))]

    #[test]
    fn jitter_of_known_pulses(
        mean_period in 100usize..250,
        deviations in prop::collection::vec(-0.1..0.1f64, 3..16),
        heights in prop::collection::vec(0.7..1.0f64, 17),
        negative in any::<bool>(),
    ) {
        // Within the 1.3 period factor every pulse and pair counts.
        let periods: Vec<usize> = deviations
            .iter()
            .map(|d| (mean_period as f64 * (1.0 + d)).round() as usize)
            .collect();
        let mut positions = vec![mean_period];
        for p in &periods {
            positions.push(positions.last().unwrap() + p);
        }
        let sign = if negative { -1.0 } else { 1.0 };
        let heights: Vec<f64> = heights[..positions.len()].iter().map(|h| sign * h).collect();
        let s = impulses(&positions, &heights, mean_period);
        let f0 = SR as f64 / mean_period as f64;
        let r = analyze_with_track(&s, SR, &F0Params::default(), &constant_track(f0, s.len()));

        let period_s: Vec<f64> = periods.iter().map(|&p| p as f64 / SR as f64).collect();
        prop_assert_eq!(r.n_periods, periods.len());
        let jitter = r.jitter_local.unwrap();
        prop_assert!((jitter - local_perturbation(&period_s)).abs() < 1e-9, "jitter {} vs {}", jitter, local_perturbation(&period_s));
        prop_assert_eq!(r.median_f0_hz, Some(f0));
        prop_assert!((r.mean_f0_hz.unwrap() - f0).abs() < 1e-9);
        prop_assert!(r.sd_f0_hz.unwrap() < 1e-9);
    }

    #[test]
    fn shimmer_of_known_pulses(
        period in 100usize..250,
        heights in prop::collection::vec(0.7..1.0f64, 4..17),
        negative in any::<bool>(),
    ) {
        // Equal periods, and heights within the 1.6 amplitude factor. The end
        // pulses have one period each and carry no amplitude.
        let positions: Vec<usize> = (1..=heights.len()).map(|k| k * period).collect();
        let sign = if negative { -1.0 } else { 1.0 };
        let signed: Vec<f64> = heights.iter().map(|h| sign * h).collect();
        let mut s = impulses(&positions, &signed, period);
        // Balance each impulse outside its amplitude window: no offset.
        for (p, h) in positions.iter().zip(&signed) {
            s[p + 2 * period / 5] -= h / 2.0;
            s[p + 3 * period / 5] -= h / 2.0;
        }
        let f0 = SR as f64 / period as f64;
        let r = analyze_with_track(&s, SR, &F0Params::default(), &constant_track(f0, s.len()));
        let inner = &heights[1..heights.len() - 1];
        let want = local_perturbation(inner);
        let shimmer = r.shimmer_local.unwrap();
        // Pulse times are interpolated, so amplitudes are not exact.
        prop_assert!((shimmer - want).abs() < 1e-5, "shimmer {} vs {}", shimmer, want);
    }

    #[test]
    fn hnr_reads_the_periodic_to_noise_power_ratio(
        snr_db in 3.0..30.0f64,
        f0 in 100.0..300.0f64,
        seed in any::<u64>(),
    ) {
        // HNR = 10 log10(P / N) for periodic power P and noise power N. Frames
        // of 80 ms scatter by about 0.2 dB.
        let s = noisy_sine(f0, snr_db, seed, SR_HNR as usize / 2);
        let hnr = analyze(&s, SR_HNR, &F0Params::default()).mean_hnr_db.unwrap();
        prop_assert!((hnr - snr_db).abs() < 1.0, "HNR {} for SNR {}", hnr, snr_db);
    }

    #[test]
    fn any_input_gives_a_finite_report(
        kind in 0u8..6,
        seed in any::<u64>(),
        n in 0usize..4000,
        f in 40.0..2000.0f64,
        track_kind in 0u8..3,
    ) {
        let s: Vec<f64> = match kind {
            0 => noise(seed, n),
            1 => (0..n).map(|i| (2.0 * PI * f * i as f64 / SR as f64).sin()).collect(),
            2 => (0..n).map(|i| (8.0 * (2.0 * PI * f * i as f64 / SR as f64).sin()).clamp(-1.0, 1.0)).collect(),
            3 => vec![0.25; n],
            4 => vec![0.0; n],
            _ => noise(seed, n).iter().map(|v| v * 1e5).collect(),
        };
        let p = F0Params::default();
        let r = match track_kind {
            0 => analyze(&s, SR, &p),
            // Hand-edited tracks: arbitrary voiced values, uneven coverage.
            1 => {
                let k = (n / 441).max(1);
                let track = F0Track {
                    times_s: (0..k).map(|i| i as f64 * 0.01).collect(),
                    f0_hz: noise(seed ^ 1, k).iter().map(|v| if *v < -0.3 { 0.0 } else { 50.0 + 600.0 * v.abs() }).collect(),
                };
                analyze_with_track(&s, SR, &p, &track)
            }
            _ => analyze_with_track(&s, SR, &p, &F0Track { times_s: vec![], f0_hz: vec![] }),
        };
        for v in [r.mean_hnr_db, r.median_f0_hz, r.mean_f0_hz] {
            prop_assert!(v.is_none_or(f64::is_finite), "{:?}", r);
        }
        for v in [r.jitter_local, r.shimmer_local, r.sd_f0_hz] {
            prop_assert!(v.is_none_or(|x| x.is_finite() && x >= 0.0), "{:?}", r);
        }
        if let Some(h) = r.mean_hnr_db {
            // Harmonicity is clamped below 1: at most 10 log10(0.999999 / 1e-6).
            prop_assert!(h <= 60.0, "{:?}", r);
        }
    }
}

#[test]
fn unvoiced_track_yields_no_pulses() {
    let positions: Vec<usize> = (0..20).map(|k| 100 + 200 * k).collect();
    let s = impulses(&positions, &[0.8; 20], 200);
    let r = analyze_with_track(&s, SR, &F0Params::default(), &constant_track(0.0, s.len()));
    assert_eq!(r.n_periods, 0);
    assert_eq!(r.jitter_local, None);
    assert_eq!(r.shimmer_local, None);
    assert_eq!(r.median_f0_hz, None);
    assert_eq!(r.mean_f0_hz, None);
    assert_eq!(r.sd_f0_hz, None);
}

#[test]
fn equal_pulses_have_zero_perturbation() {
    let positions: Vec<usize> = (1..=30).map(|k| 300 * k).collect();
    let s = impulses(&positions, &[0.6; 30], 300);
    let r = analyze_with_track(
        &s,
        SR,
        &F0Params::default(),
        &constant_track(147.0, s.len()),
    );
    assert_eq!(r.n_periods, 29);
    assert!(r.jitter_local.unwrap().abs() < 1e-12);
    assert!(r.shimmer_local.unwrap().abs() < 1e-12);
}

#[test]
fn pure_tone_harmonicity_is_clamped_below_one() {
    let s: Vec<f64> = (0..SR_HNR as usize / 2)
        .map(|i| 0.5 * (2.0 * PI * 200.0 * i as f64 / SR_HNR as f64).sin())
        .collect();
    let hnr = analyze(&s, SR_HNR, &F0Params::default())
        .mean_hnr_db
        .unwrap();
    assert!(
        hnr > 40.0 && hnr <= 10.0 * (0.999999f64 / 0.000001).log10() + 1e-9,
        "{hnr}"
    );
}

#[test]
fn noise_without_periodicity_has_no_hnr() {
    // White noise is unvoiced in the F0 track.
    let r = analyze(&noise(5, SR_HNR as usize / 2), SR_HNR, &F0Params::default());
    assert_eq!(r.mean_hnr_db, None);
}

#[test]
fn heavily_masked_tone_has_no_hnr() {
    // SNR -10 dB: harmonicity about 0.09, unvoiced in the F0 track.
    let s = noisy_sine(150.0, -10.0, 11, SR_HNR as usize / 2);
    assert_eq!(analyze(&s, SR_HNR, &F0Params::default()).mean_hnr_db, None);
}

#[test]
fn hnr_ignores_a_constant_offset() {
    // With the frame mean removed, x + c and x give identical frames.
    let s = noisy_sine(150.0, 12.0, 9, SR_HNR as usize / 2);
    let offset: Vec<f64> = s.iter().map(|v| v + 0.2).collect();
    let p = F0Params::default();
    let a = analyze(&s, SR_HNR, &p).mean_hnr_db.unwrap();
    let b = analyze(&offset, SR_HNR, &p).mean_hnr_db.unwrap();
    assert!((a - b).abs() < 0.01, "{a} dB without offset, {b} dB with");
}

#[test]
fn empty_and_one_sample_inputs_report_nothing() {
    for s in [vec![], vec![0.5]] {
        let r = analyze(&s, SR, &F0Params::default());
        assert_eq!(r.mean_hnr_db, None);
        assert_eq!(r.n_periods, 0);
        assert_eq!(r.jitter_local, None);
    }
}

/// Sine of amplitude 0.5 (power 0.125) plus uniform noise (power a^2 / 3)
/// at the given SNR, sampled at `SR_HNR`.
fn noisy_sine(f0: f64, snr_db: f64, seed: u64, n: usize) -> Vec<f64> {
    let a = (3.0 * 0.125 / 10f64.powf(snr_db / 10.0)).sqrt();
    noise(seed, n)
        .iter()
        .enumerate()
        .map(|(i, v)| 0.5 * (2.0 * PI * f0 * i as f64 / SR_HNR as f64).sin() + a * v)
        .collect()
}
