use openphon_core::pitch::{F0Params, F0Track, track_f0};
use openphon_core::voice_quality::{analyze, analyze_with_track, pulse_trains};
use openphon_core::wav::{WavData, WavError};

const SR: u32 = 44100;
const F0: f64 = 150.0;

fn harmonic_tone(dur_s: f64) -> Vec<f64> {
    let n = (dur_s * SR as f64) as usize;
    (0..n)
        .map(|i| {
            let t = i as f64 / SR as f64;
            (1..6)
                .map(|k| 0.3 / k as f64 * (2.0 * std::f64::consts::PI * F0 * k as f64 * t).sin())
                .sum::<f64>()
        })
        .collect()
}

#[test]
fn sustained_tone_period_count_matches_its_duration() {
    let r = analyze(&harmonic_tone(1.0), SR, &F0Params::default());
    // 150 periods in 1 s, less the edge frames the tracker leaves unvoiced.
    assert!((140..=150).contains(&r.n_periods), "{}", r.n_periods);
}

#[test]
fn every_voiced_stretch_contributes_periods() {
    let mut x = harmonic_tone(1.0);
    x.extend(std::iter::repeat_n(0.0, SR as usize / 2));
    x.extend(harmonic_tone(1.0));
    let one = analyze(&harmonic_tone(1.0), SR, &F0Params::default()).n_periods;
    let two = analyze(&x, SR, &F0Params::default()).n_periods;
    assert!(
        two as f64 > 1.8 * one as f64,
        "one stretch {one}, two stretches {two}"
    );
}

#[test]
fn pulse_trains_are_the_pulses_the_report_measures() {
    let mut x = harmonic_tone(1.0);
    x.extend(std::iter::repeat_n(0.0, SR as usize / 2));
    x.extend(harmonic_tone(0.5));
    let params = F0Params::default();
    let r = analyze(&x, SR, &params);
    let trains = pulse_trains(&x, SR, &params);
    assert!(trains.len() >= 2, "{} trains", trains.len());
    assert!(trains.iter().all(|t| t.windows(2).all(|w| w[1] > w[0])));
    let n: usize = trains.iter().map(|t| t.len().saturating_sub(1)).sum();
    assert_eq!(n, r.n_periods);
    // Jitter (local) recomputed from the trains as documented.
    let (mut diff, mut pairs, mut sum, mut count) = (0.0, 0usize, 0.0, 0usize);
    for t in &trains {
        let p: Vec<f64> = t.windows(2).map(|w| w[1] - w[0]).collect();
        for w in p.windows(2) {
            if (w[0] / w[1]).max(w[1] / w[0]) <= 1.3 {
                diff += (w[1] - w[0]).abs();
                pairs += 1;
            }
        }
        sum += p.iter().sum::<f64>();
        count += p.len();
    }
    let j = (diff / pairs as f64) / (sum / count as f64);
    assert!((j - r.jitter_local.unwrap()).abs() < 1e-12, "{j} {:?}", r.jitter_local);
}

#[test]
fn one_unvoiced_frame_removes_only_its_own_periods() {
    let x = harmonic_tone(1.0);
    let params = F0Params::default();
    let track = track_f0(&x, SR, &params);
    let full = analyze_with_track(&x, SR, &params, &track).n_periods;
    let mid = track.times_s.iter().position(|&t| t >= 0.5).unwrap();
    let mut f0_hz = track.f0_hz.clone();
    f0_hz[mid] = 0.0;
    let edited = F0Track {
        times_s: track.times_s.clone(),
        f0_hz,
    };
    let n = analyze_with_track(&x, SR, &params, &edited).n_periods;
    // One 10 ms frame holds 1.5 periods at 150 Hz; allow a few at the gap.
    assert!(n + 5 >= full, "unedited {full}, one frame unvoiced {n}");
}

#[test]
fn zero_sample_rate_is_rejected() {
    let mut fmt = Vec::new();
    for v in [1u16, 1] {
        fmt.extend(v.to_le_bytes());
    }
    fmt.extend(0u32.to_le_bytes());
    fmt.extend(0u32.to_le_bytes());
    fmt.extend(2u16.to_le_bytes());
    fmt.extend(16u16.to_le_bytes());
    let data = vec![0u8; 200];
    let mut bytes = b"RIFF".to_vec();
    bytes.extend(((4 + 8 + fmt.len() + 8 + data.len()) as u32).to_le_bytes());
    bytes.extend(b"WAVEfmt ");
    bytes.extend((fmt.len() as u32).to_le_bytes());
    bytes.extend(&fmt);
    bytes.extend(b"data");
    bytes.extend((data.len() as u32).to_le_bytes());
    bytes.extend(&data);
    assert_eq!(
        WavData::parse(&bytes).unwrap_err(),
        WavError::ZeroSampleRate
    );
}

#[test]
fn a_pause_adds_no_perturbation_to_a_perfect_tone() {
    let mut x = harmonic_tone(1.0);
    x.extend(std::iter::repeat_n(0.0, SR as usize / 2));
    x.extend(harmonic_tone(1.0));
    let r = analyze(&x, SR, &F0Params::default());
    let one = analyze(&harmonic_tone(1.0), SR, &F0Params::default());
    // Praat 6.1.38 reports 0 jitter and 0 shimmer for this file.
    assert!(r.jitter_local.unwrap() <= one.jitter_local.unwrap() + 1e-5);
    assert!(r.shimmer_local.unwrap() <= one.shimmer_local.unwrap() + 1e-4);
}

fn float_wav(samples: &[f32]) -> Vec<u8> {
    let mut fmt = Vec::new();
    for v in [3u16, 1] {
        fmt.extend(v.to_le_bytes());
    }
    fmt.extend(16000u32.to_le_bytes());
    fmt.extend(64000u32.to_le_bytes());
    fmt.extend(4u16.to_le_bytes());
    fmt.extend(32u16.to_le_bytes());
    let data: Vec<u8> = samples.iter().flat_map(|v| v.to_le_bytes()).collect();
    let mut bytes = b"RIFF".to_vec();
    bytes.extend(((4 + 8 + fmt.len() + 8 + data.len()) as u32).to_le_bytes());
    bytes.extend(b"WAVEfmt ");
    bytes.extend((fmt.len() as u32).to_le_bytes());
    bytes.extend(&fmt);
    bytes.extend(b"data");
    bytes.extend((data.len() as u32).to_le_bytes());
    bytes.extend(&data);
    bytes
}

#[test]
fn non_finite_float_samples_are_rejected_with_their_frame() {
    for bad in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
        let mut x = vec![0.25f32; 100];
        x[37] = bad;
        assert_eq!(
            WavData::parse(&float_wav(&x)).unwrap_err(),
            WavError::NonFiniteSample { frame: 37 }
        );
    }
    let loud = vec![1000.0f32; 10];
    assert_eq!(
        WavData::parse(&float_wav(&loud)).unwrap().samples,
        vec![1000.0; 10]
    );
}
