//! Spectrogram geometry, levels and range queries. By Parseval the one-sided
//! bins sum to sum(x^2 w^2) / sum(w^2): c^2 for a constant c, b^2 for b(-1)^n
//! and about A^2/2 for a sine.

use openphon_core::spectrogram::{
    DB_FLOOR, Spectrogram, SpectrogramParams, WindowShape, compute, compute_range, pre_emphasize,
};
use proptest::prelude::*;
use proptest::test_runner::RngSeed;
use std::f64::consts::PI;

fn config(cases: u32) -> ProptestConfig {
    ProptestConfig {
        cases,
        rng_seed: RngSeed::Fixed(0x0f70_656e_7367_7206),
        failure_persistence: None,
        ..ProptestConfig::default()
    }
}

fn shape() -> impl Strategy<Value = WindowShape> {
    prop_oneof![Just(WindowShape::Gaussian), Just(WindowShape::Hann)]
}

/// Physical window in samples: twice the effective length for the Gaussian.
fn physical_n(p: &SpectrogramParams, sr: u32) -> usize {
    let s = match p.window {
        WindowShape::Gaussian => 2.0 * p.window_s,
        WindowShape::Hann => p.window_s,
    };
    ((s * sr as f64).round() as usize).max(2)
}

fn row(sg: &Spectrogram, frame: usize) -> &[f32] {
    &sg.values_db[frame * sg.n_bins..(frame + 1) * sg.n_bins]
}

/// Linear power of a frame, summed over its bins, in Pa^2.
fn total_power(sg: &Spectrogram, frame: usize) -> f64 {
    row(sg, frame)
        .iter()
        .map(|&db| 4e-10 * 10f64.powf(db as f64 / 10.0))
        .sum()
}

fn frame_levels_match(
    s: &[f64],
    sr: u32,
    p: &SpectrogramParams,
    want_power: f64,
    tol_db: f64,
) -> Result<(), String> {
    let db = |power: f64| 10.0 * (power / 4e-10).log10();
    let sg = compute(s, sr, p);
    if sg.n_frames == 0 {
        return Err("no frames".into());
    }
    for fi in 0..sg.n_frames {
        let got = db(total_power(&sg, fi));
        if (got - db(want_power)).abs() > tol_db {
            return Err(format!("frame {fi}: {got} dB vs {} dB", db(want_power)));
        }
    }
    Ok(())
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

proptest! {
    #![proptest_config(config(64))]

    #[test]
    fn geometry_follows_the_window_hop_and_band(
        sr in prop::sample::select(vec![8000u32, 11025, 16000, 22050, 44100, 48000]),
        window_s in 0.001..0.03f64,
        step in 0.0005..0.02f64,
        max_freq in 50.0..30000.0f64,
        window in shape(),
        len in 0usize..6000,
    ) {
        let p = SpectrogramParams { window_s, time_step_s: step, max_freq_hz: max_freq, pre_emphasis_hz: 0.0, window };
        let sg = compute(&vec![0.1; len], sr, &p);
        let n = physical_n(&p, sr);
        let dt = 1.0 / sr as f64;
        let fft_n = (sr as f64 / sg.freq_step_hz).round() as usize;
        prop_assert!(fft_n.is_power_of_two() && fft_n >= n && fft_n < 2 * n, "fft {} for window {}", fft_n, n);
        let hop = (sg.time_step_s * sr as f64).round() as usize;
        prop_assert!((hop as f64 * dt - sg.time_step_s).abs() < 1e-12);
        prop_assert!((sg.time_step_s - step).abs() <= 0.5 * dt + 1e-12);
        prop_assert!((sg.first_time_s - (n / 2) as f64 * dt).abs() < 1e-12);
        let frames = if len >= n { (len - n) / hop + 1 } else { 0 };
        prop_assert_eq!(sg.n_frames, frames);
        prop_assert_eq!(sg.values_db.len(), sg.n_frames * sg.n_bins);
        // Bins reach the band top (clamped to Nyquist) and stop there.
        let top = max_freq.min(sr as f64 / 2.0);
        let df = sg.freq_step_hz;
        prop_assert!((sg.n_bins - 1) as f64 * df <= top + 1e-9);
        prop_assert!(sg.n_bins as f64 * df > top || sg.n_bins == fft_n / 2 + 1);
    }

    #[test]
    fn pure_tone_peaks_in_its_nearest_bin(
        sr in prop::sample::select(vec![16000u32, 22050, 44100, 48000]),
        rel in 0.05..0.45f64,
        amp in 1e-3..1.0f64,
        phase in 0.0..(2.0 * PI),
        window_s in 0.003..0.02f64,
        window in shape(),
    ) {
        let f = rel * sr as f64;
        let p = SpectrogramParams { window_s, time_step_s: 0.002, max_freq_hz: sr as f64, pre_emphasis_hz: 0.0, window };
        let n = physical_n(&p, sr);
        let s: Vec<f64> = (0..3 * n).map(|i| amp * (2.0 * PI * f * i as f64 / sr as f64 + phase).sin()).collect();
        let sg = compute(&s, sr, &p);
        let mid = sg.n_frames / 2;
        let r = row(&sg, mid);
        let peak = (0..sg.n_bins).max_by(|&a, &b| r[a].total_cmp(&r[b])).unwrap();
        let pos = f / sg.freq_step_hz;
        // Off-centre tones peak in the nearer bin; near the midpoint either.
        if (pos.fract() - 0.5).abs() > 0.1 {
            prop_assert_eq!(peak, pos.round() as usize, "tone at bin {}", pos);
        } else {
            prop_assert!(peak == pos.floor() as usize || peak == pos.ceil() as usize);
        }
    }

    #[test]
    fn bins_sum_to_the_frame_power(
        sr in prop::sample::select(vec![8000u32, 16000, 44100]),
        window in shape(),
        window_s in 0.002..0.02f64,
        level in 0.01..1.0f64,
    ) {
        let p = SpectrogramParams { window_s, time_step_s: 0.005, max_freq_hz: 1e9, pre_emphasis_hz: 0.0, window };
        let n = 3 * physical_n(&p, sr);
        // Exact for any window; f32 storage limits the sum to ~1e-5 dB.
        prop_assert!(frame_levels_match(&vec![level; n], sr, &p, level * level, 1e-4).is_ok());
        let nyquist: Vec<f64> = (0..n).map(|i| if i % 2 == 0 { level } else { -level }).collect();
        prop_assert!(frame_levels_match(&nyquist, sr, &p, level * level, 1e-4).is_ok());
    }

    #[test]
    fn sine_power_is_half_its_squared_amplitude(
        sr in prop::sample::select(vec![8000u32, 16000, 44100]),
        window in shape(),
        window_s in 0.01..0.03f64,
        level in 0.01..1.0f64,
        rel in 0.1..0.4f64,
    ) {
        // The w^2-weighted mean of sin^2 differs from 1/2 by the transform of
        // w^2 at 2f, below 1e-5 for both windows.
        let p = SpectrogramParams { window_s, time_step_s: 0.005, max_freq_hz: 1e9, pre_emphasis_hz: 0.0, window };
        let n = 3 * physical_n(&p, sr);
        let f = rel * sr as f64;
        let sine: Vec<f64> = (0..n).map(|i| level * (2.0 * PI * f * i as f64 / sr as f64).sin()).collect();
        let r = frame_levels_match(&sine, sr, &p, level * level / 2.0, 1e-3);
        prop_assert!(r.is_ok(), "{:?}", r);
    }

    #[test]
    fn symmetric_windows_make_reversal_mirror_the_frames(
        seed in any::<u64>(),
        frames in 1usize..5,
        window in shape(),
    ) {
        let sr = 16000u32;
        let p = SpectrogramParams { window_s: 0.005, time_step_s: 0.002, max_freq_hz: 8000.0, pre_emphasis_hz: 0.0, window };
        let n = physical_n(&p, sr);
        let len = n + (frames - 1) * 32;
        let s = noise(seed, len);
        let r: Vec<f64> = s.iter().rev().copied().collect();
        let a = compute(&s, sr, &p);
        let b = compute(&r, sr, &p);
        prop_assert_eq!(a.n_frames, frames);
        for j in 0..frames {
            for (x, y) in row(&a, j).iter().zip(row(&b, frames - 1 - j)) {
                prop_assert!((x - y).abs() < 1e-3, "frame {}: {} vs {}", j, x, y);
            }
        }
    }

    #[test]
    fn range_returns_exactly_the_frames_centred_inside_it(
        seed in any::<u64>(),
        sr in prop::sample::select(vec![8000u32, 16000, 22050]),
        len in 0usize..4000,
        a in -400i64..4400,
        b in -400i64..4400,
        pre_emphasis in prop::sample::select(vec![0.0f64, 50.0]),
        window in shape(),
        step in 0.001..0.01f64,
    ) {
        let p = SpectrogramParams { window_s: 0.004, time_step_s: step, max_freq_hz: 4000.0, pre_emphasis_hz: pre_emphasis, window };
        let s = noise(seed, len);
        // Half-sample times never coincide with a frame centre.
        let (t0, t1) = ((a as f64 + 0.5) / sr as f64, (b as f64 + 0.5) / sr as f64);
        let whole = compute(&s, sr, &p);
        let part = compute_range(&s, sr, &p, t0, t1);
        let inside: Vec<usize> = (0..whole.n_frames)
            .filter(|&k| {
                let c = whole.first_time_s + k as f64 * whole.time_step_s;
                c >= t0 && c <= t1
            })
            .collect();
        prop_assert_eq!(part.n_frames, inside.len());
        prop_assert_eq!(part.n_bins, whole.n_bins);
        prop_assert_eq!(part.values_db.len(), part.n_frames * part.n_bins);
        prop_assert_eq!(part.time_step_s, whole.time_step_s);
        prop_assert_eq!(part.freq_step_hz, whole.freq_step_hz);
        if let Some(&k0) = inside.first() {
            prop_assert!((part.first_time_s - (whole.first_time_s + k0 as f64 * whole.time_step_s)).abs() < 1e-9);
            for (fi, &k) in inside.iter().enumerate() {
                for (x, y) in row(&part, fi).iter().zip(row(&whole, k)) {
                    prop_assert!((x - y).abs() < 1e-4, "frame {}: {} vs {}", k, x, y);
                }
            }
        }
    }

    #[test]
    fn pre_emphasis_is_the_first_order_difference(
        x in prop::collection::vec(-1.0..1.0f64, 0..200),
        from_hz in prop_oneof![Just(0.0f64), Just(-10.0), 1.0..2000.0],
        sr in prop::sample::select(vec![8000.0f64, 11000.0, 44100.0]),
    ) {
        let mut y = x.clone();
        pre_emphasize(&mut y, sr, from_hz);
        if from_hz <= 0.0 {
            prop_assert_eq!(&y, &x);
        } else {
            // y[i] = x[i] - a x[i-1], a = exp(-2 pi F / sr): unity gain at DC
            // scaled by (1 - a), +6 dB/oct above the corner F.
            let a = (-2.0 * PI * from_hz / sr).exp();
            for i in 0..x.len() {
                let want = if i == 0 { x[0] } else { x[i] - a * x[i - 1] };
                prop_assert!((y[i] - want).abs() < 1e-15, "sample {}", i);
            }
        }
    }

    #[test]
    fn any_input_gives_levels_at_or_above_the_floor(
        s in prop::collection::vec(prop_oneof![-1e6..1e6f64, Just(0.0), -1e-150..1e-150f64], 0..1500),
        sr in prop::sample::select(vec![1u32, 8000, 44100]),
        window_s in prop::sample::select(vec![1e-5f64, 0.005, 0.05]),
        step in prop::sample::select(vec![1e-6f64, 0.002, 0.1]),
        max_freq in prop::sample::select(vec![0.0f64, 100.0, 5000.0, 1e9]),
        pre_emphasis in prop::sample::select(vec![0.0f64, 50.0, 1e5]),
        window in shape(),
        range in (-1.0..1.0f64, -1.0..1.0f64),
    ) {
        let p = SpectrogramParams { window_s, time_step_s: step, max_freq_hz: max_freq, pre_emphasis_hz: pre_emphasis, window };
        for sg in [compute(&s, sr, &p), compute_range(&s, sr, &p, range.0, range.1)] {
            prop_assert_eq!(sg.values_db.len(), sg.n_frames * sg.n_bins);
            prop_assert!(sg.n_bins >= 1);
            prop_assert!(sg.values_db.iter().all(|v| v.is_finite() && *v >= DB_FLOOR));
        }
    }
}

#[test]
fn hann_needs_half_the_samples_of_the_gaussian_window() {
    // Same effective length: the Gaussian's physical window is twice as long.
    let s = vec![0.1; 10_000];
    let p = |window| SpectrogramParams {
        window_s: 0.01,
        time_step_s: 0.01,
        window,
        ..Default::default()
    };
    let g = compute(&s, 10_000, &p(WindowShape::Gaussian));
    let h = compute(&s, 10_000, &p(WindowShape::Hann));
    assert_eq!(g.first_time_s, 0.01);
    assert_eq!(h.first_time_s, 0.005);
    assert_eq!(g.n_frames, (10_000 - 200) / 100 + 1);
    assert_eq!(h.n_frames, (10_000 - 100) / 100 + 1);
    assert_eq!(g.freq_step_hz, 10_000.0 / 256.0);
    assert_eq!(h.freq_step_hz, 10_000.0 / 128.0);
}

#[test]
fn signal_shorter_than_the_window_has_no_frames() {
    let p = SpectrogramParams::default();
    let n = physical_n(&p, 44100);
    assert_eq!(compute(&vec![0.5; n - 1], 44100, &p).n_frames, 0);
    assert_eq!(compute(&vec![0.5; n], 44100, &p).n_frames, 1);
    assert_eq!(
        compute_range(&vec![0.5; n - 1], 44100, &p, 0.0, 1.0).n_frames,
        0
    );
}

#[test]
fn impulse_spectra_follow_the_window_weights() {
    // A unit impulse at sample i has |X_k| = w_i in every bin: level w_i^2 *
    // scale / (fft_n * sum w^2), 3 dB lower at DC and Nyquist.
    let sr = 10_000u32;
    let e12 = (-12.0f64).exp();
    for (window, window_s, quarter_weight) in [
        (WindowShape::Hann, 0.0101, 0.5),
        (
            WindowShape::Gaussian,
            0.00505,
            ((-3.0f64).exp() - e12) / (1.0 - e12),
        ),
    ] {
        let p = SpectrogramParams {
            window_s,
            time_step_s: 0.01,
            max_freq_hz: 1e9,
            pre_emphasis_hz: 0.0,
            window,
        };
        assert_eq!(physical_n(&p, sr), 101);
        let spectrum = |at: usize| {
            let mut s = vec![0.0; 101];
            s[at] = 1.0;
            let sg = compute(&s, sr, &p);
            assert_eq!((sg.n_frames, sg.n_bins), (1, 65));
            row(&sg, 0).to_vec()
        };
        for edge in [0, 100] {
            assert!(
                spectrum(edge).iter().all(|&v| v == DB_FLOOR),
                "{window:?} edge {edge}"
            );
        }
        let centre = spectrum(50);
        for k in 1..64 {
            assert!((centre[k] - centre[1]).abs() < 1e-4, "{window:?} bin {k}");
        }
        for k in [0, 64] {
            assert!(
                (centre[1] - centre[k] - 10.0 * 2f32.log10()).abs() < 1e-4,
                "{window:?} bin {k}"
            );
        }
        let quarter = spectrum(25);
        let drop = 20.0 * quarter_weight.log10();
        for k in 0..65 {
            assert!(
                ((quarter[k] - centre[k]) as f64 - drop).abs() < 1e-3,
                "{window:?} bin {k}"
            );
        }
        if window == WindowShape::Hann {
            // Symmetric N-point Hann: sum of w^2 = 0.375 (N - 1).
            let want = 10.0 * (2.0 / (128.0 * 0.375 * 100.0) / 4e-10f64).log10();
            assert!(
                (centre[1] as f64 - want).abs() < 1e-4,
                "{} vs {want}",
                centre[1]
            );
        }
    }
}

/// Dyadic grid: 8192 Hz, 64-sample Gaussian window (centre offset 32),
/// 16-sample hop; frame k is centred exactly at (16 k + 32) / 8192 s.
fn dyadic() -> (u32, SpectrogramParams) {
    (
        8192,
        SpectrogramParams {
            window_s: 1.0 / 256.0,
            time_step_s: 1.0 / 512.0,
            max_freq_hz: 4096.0,
            pre_emphasis_hz: 50.0,
            window: WindowShape::Gaussian,
        },
    )
}

fn centre(k: usize) -> f64 {
    (16 * k + 32) as f64 / 8192.0
}

#[test]
fn range_bounds_are_inclusive_frame_centres() {
    let (sr, p) = dyadic();
    let s = noise(4, 64 + 16 * 20);
    let whole = compute(&s, sr, &p);
    assert_eq!(whole.n_frames, 21);
    for (t0, t1, first, count) in [
        (centre(7), centre(7), 7, 1),
        (centre(7), centre(9), 7, 3),
        (centre(7) - 1e-6, centre(7) + 1e-6, 7, 1),
        (centre(20) - 1e-6, 10.0, 20, 1),
        (0.0, centre(0), 0, 1),
        (centre(7) + 1e-6, centre(8) - 1e-6, 0, 0),
    ] {
        let part = compute_range(&s, sr, &p, t0, t1);
        assert_eq!(part.n_frames, count, "[{t0}, {t1}]");
        if count > 0 {
            assert_eq!(part.first_time_s, centre(first));
            assert_eq!(
                part.values_db[..],
                whole.values_db[first * whole.n_bins..(first + count) * whole.n_bins]
            );
        }
    }
}

#[test]
fn range_over_a_single_frame_signal() {
    let (sr, p) = dyadic();
    let s = noise(5, 64);
    let part = compute_range(&s, sr, &p, 0.0, 1.0);
    assert_eq!(part.n_frames, 1);
    assert_eq!(part.values_db, compute(&s, sr, &p).values_db);
}
