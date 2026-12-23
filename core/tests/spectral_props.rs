//! Spectral moments against closed forms. Every component is on an exact FFT
//! bin, without leakage, and the power spectrum is a set of point masses:
//! (aN/2)^2 for a cosine of amplitude a, (cN)^2 for a DC level c and (bN)^2
//! for b(-1)^n.

use openphon_core::spectral::{SpectralMoments, moments};
use proptest::prelude::*;
use proptest::test_runner::RngSeed;
use std::f64::consts::PI;

fn config(cases: u32) -> ProptestConfig {
    ProptestConfig {
        cases,
        rng_seed: RngSeed::Fixed(0x0f70_656e_7370_6305),
        failure_persistence: None,
        ..ProptestConfig::default()
    }
}

/// Moments of point masses `w` at frequencies `f`.
fn point_mass_moments(f: &[f64], w: &[f64]) -> SpectralMoments {
    let total: f64 = w.iter().sum();
    let cog = f.iter().zip(w).map(|(f, w)| f * w).sum::<f64>() / total;
    let m = |i: i32| {
        f.iter()
            .zip(w)
            .map(|(f, w)| w * (f - cog).powi(i))
            .sum::<f64>()
            / total
    };
    SpectralMoments {
        cog_hz: cog,
        sd_hz: m(2).sqrt(),
        skewness: m(3) / m(2).powf(1.5),
        kurtosis: m(4) / (m(2) * m(2)) - 3.0,
    }
}

fn close(got: &SpectralMoments, want: &SpectralMoments, scale_hz: f64) -> Result<(), String> {
    let checks = [
        ("cog", got.cog_hz, want.cog_hz, 1e-7 * scale_hz),
        ("sd", got.sd_hz, want.sd_hz, 1e-7 * scale_hz),
        (
            "skew",
            got.skewness,
            want.skewness,
            1e-6 * (1.0 + want.skewness.abs()),
        ),
        (
            "kurt",
            got.kurtosis,
            want.kurtosis,
            1e-6 * (1.0 + want.kurtosis.abs()),
        ),
    ];
    for (name, g, w, tol) in checks {
        if (g - w).abs() > tol {
            return Err(format!("{name}: {g} vs {w}"));
        }
    }
    Ok(())
}

fn cosine(n: usize, bin: usize, amp: f64, phase: f64) -> impl Iterator<Item = f64> {
    (0..n).map(move |i| amp * (2.0 * PI * (bin * i) as f64 / n as f64 + phase).cos())
}

proptest! {
    #![proptest_config(config(128))]

    #[test]
    fn two_on_bin_tones_give_two_point_moments(
        log2n in 4u32..13,
        bins in (0.0..1.0f64, 0.0..1.0f64),
        amps in (0.3..3.0f64, 0.3..3.0f64),
        phases in (0.0..(2.0 * PI), 0.0..(2.0 * PI)),
        sr in 100u32..200_000,
    ) {
        let n = 1usize << log2n;
        let k1 = 1 + (bins.0 * (n / 2 - 2) as f64) as usize;
        let k2 = 1 + (bins.1 * (n / 2 - 2) as f64) as usize;
        prop_assume!(k1 != k2);
        let s: Vec<f64> = cosine(n, k1, amps.0, phases.0)
            .zip(cosine(n, k2, amps.1, phases.1))
            .map(|(a, b)| a + b)
            .collect();
        let df = sr as f64 / n as f64;
        let want = point_mass_moments(
            &[k1 as f64 * df, k2 as f64 * df],
            &[amps.0 * amps.0, amps.1 * amps.1],
        );
        let got = moments(&s, sr).unwrap();
        prop_assert!(close(&got, &want, sr as f64).is_ok(), "{:?}", close(&got, &want, sr as f64));
    }

    #[test]
    fn dc_and_nyquist_carry_single_weight(
        log2n in 3u32..12,
        bin in 0.0..1.0f64,
        dc in 0.2..2.0f64,
        tone in 0.2..2.0f64,
        nyq in 0.2..2.0f64,
    ) {
        let n = 1usize << log2n;
        let k = 1 + (bin * (n / 2 - 2) as f64) as usize;
        let s: Vec<f64> = cosine(n, k, tone, 0.3)
            .enumerate()
            .map(|(i, v)| v + dc + if i % 2 == 0 { nyq } else { -nyq })
            .collect();
        let sr = 16000u32;
        let df = sr as f64 / n as f64;
        // Relative weights: DC c^2, tone a^2/4, Nyquist b^2 (all over N^2).
        let want = point_mass_moments(
            &[0.0, k as f64 * df, (n / 2) as f64 * df],
            &[dc * dc, tone * tone / 4.0, nyq * nyq],
        );
        let got = moments(&s, sr).unwrap();
        prop_assert!(close(&got, &want, sr as f64).is_ok(), "{:?}", close(&got, &want, sr as f64));
    }

    #[test]
    fn moments_ignore_level_and_scale_with_sample_rate(
        s in prop::collection::vec(-1.0..1.0f64, 8..600),
        gain in prop_oneof![1e-6..1e-3f64, 0.5..2.0, 10.0..1e4],
        sr in 1000u32..100_000,
    ) {
        let base = moments(&s, sr);
        prop_assume!(base.is_some());
        let base = base.unwrap();
        let louder: Vec<f64> = s.iter().map(|v| v * gain).collect();
        let g = moments(&louder, sr).unwrap();
        let tol = |x: f64| 1e-9 * (1.0 + x.abs());
        prop_assert!((g.cog_hz - base.cog_hz).abs() <= tol(sr as f64));
        prop_assert!((g.sd_hz - base.sd_hz).abs() <= tol(sr as f64));
        prop_assert!((g.skewness - base.skewness).abs() <= tol(base.skewness));
        prop_assert!((g.kurtosis - base.kurtosis).abs() <= tol(base.kurtosis));
        // Doubling the rate doubles every frequency, leaving shape unchanged.
        let d = moments(&s, 2 * sr).unwrap();
        prop_assert!((d.cog_hz - 2.0 * base.cog_hz).abs() <= tol(sr as f64));
        prop_assert!((d.sd_hz - 2.0 * base.sd_hz).abs() <= tol(sr as f64));
        prop_assert!((d.skewness - base.skewness).abs() <= tol(base.skewness));
        prop_assert!((d.kurtosis - base.kurtosis).abs() <= tol(base.kurtosis));
    }

    #[test]
    fn padding_to_the_next_power_of_two_is_internal(
        s in prop::collection::vec(-1.0..1.0f64, 9..700),
    ) {
        let mut padded = s.clone();
        padded.resize(s.len().next_power_of_two(), 0.0);
        prop_assert_eq!(moments(&s, 22050), moments(&padded, 22050));
    }

    #[test]
    fn any_input_gives_none_or_finite_moments_in_band(
        s in prop::collection::vec(
            prop_oneof![-1e6..1e6f64, Just(0.0), Just(1.0), Just(-1.0), -1e-150..1e-150f64],
            0..300,
        ),
        dc in prop_oneof![Just(0.0), -1.0..1.0f64],
        sr in prop::sample::select(vec![1u32, 8000, 44100]),
    ) {
        let s: Vec<f64> = s.iter().map(|v| v + dc).collect();
        if let Some(m) = moments(&s, sr) {
            prop_assert!(m.cog_hz.is_finite() && m.sd_hz.is_finite());
            prop_assert!(m.skewness.is_finite() && m.kurtosis.is_finite(), "{:?}", m);
            prop_assert!(m.cog_hz >= 0.0 && m.cog_hz <= sr as f64 / 2.0 + 1e-9);
            prop_assert!(m.sd_hz > 0.0);
            // Excess kurtosis of any distribution is at least skew^2 - 2.
            prop_assert!(m.kurtosis >= m.skewness * m.skewness - 2.0 - 1e-6);
        }
    }
}

#[test]
fn eight_samples_is_the_shortest_slice() {
    // Equal on-bin cosines at bins 1 and 2 of 8 (1000 and 2000 Hz at 8 kHz).
    let s: Vec<f64> = cosine(8, 1, 1.0, 0.0)
        .zip(cosine(8, 2, 1.0, 0.0))
        .map(|(a, b)| a + b)
        .collect();
    assert!(moments(&s[..7], 8000).is_none());
    let m = moments(&s, 8000).unwrap();
    assert!((m.cog_hz - 1500.0).abs() < 1e-9, "{m:?}");
    assert!((m.sd_hz - 500.0).abs() < 1e-9, "{m:?}");
}

#[test]
fn spread_free_spectrum_is_none() {
    // All power at 0 Hz: zero variance, undefined skewness and kurtosis.
    assert_eq!(moments(&[0.5; 64], 44100), None);
    assert_eq!(moments(&[0.0; 64], 44100), None);
}
