//! Spectral moments and the spectrogram against analytic spectra.

mod common;

use common::*;
use openphon_core::spectral::moments;
use openphon_core::spectrogram::{SpectrogramParams, WindowShape, compute};
use proptest::prelude::*;

/// Equal-amplitude tones on every FFT bin from `k0` to `k1` of an
/// `n`-sample frame (n a power of two, so there is no padding or leakage).
fn flat_band(n: usize, k0: usize, k1: usize, seed: u64) -> Vec<f64> {
    let mut g = Lcg::new(seed);
    let phases: Vec<f64> = (k0..=k1).map(|_| TAU * g.uniform()).collect();
    (0..n)
        .map(|i| {
            (k0..=k1)
                .zip(&phases)
                .map(|(k, p)| (TAU * k as f64 * i as f64 / n as f64 + p).cos())
                .sum()
        })
        .collect()
}

#[test]
fn flat_band_has_the_moments_of_a_uniform() {
    let sr = 16000;
    let n = 4096;
    let df = sr as f64 / n as f64;
    for (k0, k1) in [(100usize, 300usize), (900, 1200), (1500, 2040)] {
        let m = moments(&flat_band(n, k0, k1, 3), sr).unwrap();
        let bins = (k1 - k0 + 1) as f64;
        let cog = 0.5 * (k0 + k1) as f64 * df;
        let sd = ((bins * bins - 1.0) / 12.0).sqrt() * df;
        let kurt = -6.0 * (bins * bins + 1.0) / (5.0 * (bins * bins - 1.0));
        assert!(
            (m.cog_hz - cog).abs() < 1e-6 * cog,
            "{k0}-{k1}: cog {} vs {cog}",
            m.cog_hz
        );
        assert!(
            (m.sd_hz - sd).abs() < 1e-6 * sd,
            "{k0}-{k1}: sd {} vs {sd}",
            m.sd_hz
        );
        assert!(m.skewness.abs() < 1e-6, "{k0}-{k1}: skew {}", m.skewness);
        assert!(
            (m.kurtosis - kurt).abs() < 1e-6,
            "{k0}-{k1}: kurt {} vs {kurt}",
            m.kurtosis
        );
    }
}

#[test]
fn moments_ignore_gain_polarity_and_time_reversal() {
    let x = add_noise(&sine(3000.0, 0.3, 22050, 0.1), 3.0, 4);
    let base = moments(&x, 22050).unwrap();
    let variants: Vec<Vec<f64>> = vec![
        x.iter().map(|v| v * 1e-3).collect(),
        x.iter().map(|v| -v).collect(),
        x.iter().rev().copied().collect(),
    ];
    for y in &variants {
        let m = moments(y, 22050).unwrap();
        assert!((m.cog_hz - base.cog_hz).abs() < 1e-9 * base.cog_hz);
        assert!((m.sd_hz - base.sd_hz).abs() < 1e-9 * base.sd_hz);
        assert!((m.skewness - base.skewness).abs() < 1e-9);
        assert!((m.kurtosis - base.kurtosis).abs() < 1e-9 * base.kurtosis.abs().max(1.0));
    }
}

#[test]
fn moments_in_hz_scale_with_the_sample_rate() {
    let x = add_noise(&sine(2000.0, 0.3, 16000, 0.05), 0.0, 9);
    let a = moments(&x, 16000).unwrap();
    let b = moments(&x, 48000).unwrap();
    assert!((b.cog_hz - 3.0 * a.cog_hz).abs() < 1e-9 * b.cog_hz);
    assert!((b.sd_hz - 3.0 * a.sd_hz).abs() < 1e-9 * b.sd_hz);
    assert!((b.skewness - a.skewness).abs() < 1e-9);
    assert!((b.kurtosis - a.kurtosis).abs() < 1e-9);
}

proptest! {
    #![proptest_config(ProptestConfig { cases: 64, ..ProptestConfig::default() })]

    #[test]
    fn moments_satisfy_distribution_inequalities(
        len in 8usize..3000,
        seed in any::<u64>(),
        tone in 0.0f64..1.0,
        sr in prop::sample::select(vec![8000u32, 16000, 44100]),
    ) {
        let f = 50.0 + tone * (sr as f64 / 2.0 - 100.0);
        let x: Vec<f64> = white_noise(len, seed)
            .iter()
            .enumerate()
            .map(|(i, v)| v + 3.0 * (TAU * f * i as f64 / sr as f64).sin())
            .collect();
        let m = moments(&x, sr).unwrap();
        prop_assert!(m.cog_hz >= 0.0 && m.cog_hz <= sr as f64 / 2.0);
        prop_assert!(m.sd_hz > 0.0 && m.sd_hz <= sr as f64 / 2.0);
        // Pearson: excess kurtosis >= skewness^2 - 2 for any distribution.
        prop_assert!(m.kurtosis >= m.skewness * m.skewness - 2.0 - 1e-9);
    }
}

fn spectrogram(x: &[f64], sr: u32, window: WindowShape) -> openphon_core::spectrogram::Spectrogram {
    compute(
        x,
        sr,
        &SpectrogramParams {
            window,
            ..Default::default()
        },
    )
}

#[test]
fn click_appears_at_its_frame_time() {
    for sr in [16000, 44100] {
        for window in [WindowShape::Gaussian, WindowShape::Hann] {
            for at in [0.1234, 0.3, 0.4567] {
                let mut x = vec![0.0; sr as usize / 2];
                x[(at * sr as f64) as usize] = 1.0;
                let sg = spectrogram(&x, sr, window);
                let energy: Vec<f64> = (0..sg.n_frames)
                    .map(|f| {
                        sg.values_db[f * sg.n_bins..(f + 1) * sg.n_bins]
                            .iter()
                            .map(|db| 10f64.powf(*db as f64 / 10.0))
                            .sum()
                    })
                    .collect();
                let peak = (0..energy.len())
                    .max_by(|&a, &b| energy[a].total_cmp(&energy[b]))
                    .unwrap();
                let time = sg.first_time_s + peak as f64 * sg.time_step_s;
                assert!(
                    (time - at).abs() <= 0.5 * sg.time_step_s + 1.0 / sr as f64,
                    "{window:?} at {sr}: click at {at}, peak frame {time}"
                );
            }
        }
    }
}

#[test]
fn tone_peaks_at_its_frequency_at_every_rate() {
    for sr in [8000, 16000, 22050, 44100, 48000] {
        for freq in [300.0, 1000.0, 2500.0] {
            let sg = spectrogram(&sine(freq, 0.5, sr, 0.2), sr, WindowShape::Gaussian);
            let frame = sg.n_frames / 2;
            let row = &sg.values_db[frame * sg.n_bins..(frame + 1) * sg.n_bins];
            let peak = (0..row.len())
                .max_by(|&a, &b| row[a].total_cmp(&row[b]))
                .unwrap();
            assert!(
                (peak as f64 * sg.freq_step_hz - freq).abs() <= sg.freq_step_hz,
                "{freq} Hz at {sr}"
            );
        }
    }
}

#[test]
fn spectrogram_level_follows_amplitude() {
    let sr = 22050;
    let level = |amp: f64| {
        let sg = spectrogram(&sine(1000.0, amp, sr, 0.2), sr, WindowShape::Gaussian);
        let frame = sg.n_frames / 2;
        sg.values_db[frame * sg.n_bins..(frame + 1) * sg.n_bins]
            .iter()
            .fold(f32::MIN, |m, v| m.max(*v)) as f64
    };
    let base = level(0.5);
    for amp in [0.05, 0.005] {
        assert!((base - level(amp) - 20.0 * (0.5 / amp).log10()).abs() < 1e-3);
    }
}
