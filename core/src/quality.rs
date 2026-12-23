//! Recording-quality indicators: clipping and an estimate of the
//! signal-to-noise ratio. No analysis uses them.
//!
//! The ratio compares loud with quiet frames. There is no estimate where the
//! quiet frames are voice, as in a sustained vowel.

/// One 16-bit step below full scale. Samples at or beyond it count as clipped:
/// converters rarely reach the exact rail.
const CLIP_LEVEL: f64 = 32766.0 / 32768.0;

/// Frame length for the level distribution (10 ms hop, no overlap).
const FRAME_S: f64 = 0.01;

/// Display floor for the peak level of an all-zero file.
const PEAK_FLOOR_DBFS: f64 = -120.0;

/// Highest ratio reported; beyond it the quiet frames are digital silence.
const SNR_CAP_DB: f64 = 96.0;

/// Periods looked for in the quiet frames, in seconds: F0 from 60 to 500 Hz.
/// A higher voice repeats at a multiple of its period within that range.
const MIN_PERIOD_S: f64 = 1.0 / 500.0;
const MAX_PERIOD_S: f64 = 1.0 / 60.0;

/// Sample rate, approximately, at which those periods are looked for.
const PERIOD_RATE_HZ: f64 = 16000.0;

/// Quiet frames examined at most, spread over all of them.
const MAX_QUIET_FRAMES: usize = 200;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct QualityReport {
    /// Highest sample magnitude, in dB re full scale (<= 0).
    pub peak_dbfs: f64,
    /// Percentage of samples at or above the clip level.
    pub clipped_pct: f64,
    /// Estimated signal-to-noise ratio in dB: the 90th over the 10th
    /// percentile of 10 ms RMS levels. `None` when the file is too short or
    /// silent, or when its quiet frames hold more voice than noise.
    pub est_snr_db: Option<f64>,
}

pub fn assess(samples: &[f64], sample_rate: u32) -> QualityReport {
    let peak = samples.iter().fold(0.0f64, |m, &s| m.max(s.abs()));
    let peak_dbfs = if peak > 0.0 {
        (20.0 * peak.log10()).max(PEAK_FLOOR_DBFS)
    } else {
        PEAK_FLOOR_DBFS
    };
    let clipped = samples.iter().filter(|s| s.abs() >= CLIP_LEVEL).count();
    let clipped_pct = if samples.is_empty() {
        0.0
    } else {
        100.0 * clipped as f64 / samples.len() as f64
    };

    QualityReport {
        peak_dbfs,
        clipped_pct,
        est_snr_db: estimate_snr(samples, sample_rate),
    }
}

fn estimate_snr(samples: &[f64], sample_rate: u32) -> Option<f64> {
    let frame = ((sample_rate as f64 * FRAME_S) as usize).max(1);
    let mut frames: Vec<(f64, usize)> = samples
        .chunks_exact(frame)
        .enumerate()
        .map(|(i, c)| {
            let power = c.iter().map(|s| s * s).sum::<f64>() / c.len() as f64;
            (power.sqrt(), i * frame + frame / 2)
        })
        .collect();
    // Too few frames for percentiles.
    let n = frames.len();
    if n < 10 {
        return None;
    }
    frames.sort_by(|a, b| a.0.total_cmp(&b.0));
    let p10 = frames[n / 10].0;
    let p90 = frames[n * 9 / 10].0;
    if p90 <= 0.0 {
        return None; // all silence
    }
    if p10 <= 0.0 {
        return Some(SNR_CAP_DB); // quietest frames are digital silence
    }
    // The frames that set the 10th percentile: the 5th to the 15th.
    let quiet = &frames[n / 20..(3 * n).div_ceil(20)];
    let mut voice: Vec<f64> = quiet
        .iter()
        .step_by(quiet.len().div_ceil(MAX_QUIET_FRAMES))
        .map(|&(_, centre)| periodic_share(samples, sample_rate, centre))
        .collect();
    voice.sort_by(f64::total_cmp);
    if voice[voice.len() / 2] > 0.5 {
        return None;
    }
    Some((20.0 * (p90 / p10).log10()).min(SNR_CAP_DB))
}

/// Share of the energy around sample `centre` that repeats after one period of
/// a voice: the highest normalized cross-correlation between two stretches of
/// the longest period. The first difference attenuates mains hum and rumble.
fn periodic_share(samples: &[f64], sample_rate: u32, centre: usize) -> f64 {
    let step = ((sample_rate as f64 / PERIOD_RATE_HZ).round() as usize).max(1);
    let rate = sample_rate as f64 / step as f64;
    let longest = (rate * MAX_PERIOD_S).ceil() as usize;
    let shortest = ((rate * MIN_PERIOD_S) as usize).max(1);
    let span = (2 * longest + 1) * step;
    if samples.len() < span {
        return 0.0;
    }
    let start = centre.saturating_sub(span / 2).min(samples.len() - span);
    let means: Vec<f64> = samples[start..start + span]
        .chunks_exact(step)
        .map(|c| c.iter().sum::<f64>() / step as f64)
        .collect();
    let x: Vec<f64> = means.windows(2).map(|w| w[1] - w[0]).collect();
    let dot = |a: &[f64], b: &[f64]| a.iter().zip(b).map(|(p, q)| p * q).sum::<f64>();
    let first = &x[..longest];
    let energy = dot(first, first);
    (shortest..=longest)
        .map(|lag| {
            let second = &x[lag..lag + longest];
            let both = (energy * dot(second, second)).sqrt();
            if both > 0.0 {
                dot(first, second) / both
            } else {
                0.0
            }
        })
        .fold(0.0, f64::max)
}

#[cfg(test)]
mod tests {
    use super::*;

    const SR: u32 = 16000;

    fn sine(freq: f64, amp: f64, dur_s: f64) -> Vec<f64> {
        (0..(SR as f64 * dur_s) as usize)
            .map(|i| amp * (2.0 * std::f64::consts::PI * freq * i as f64 / SR as f64).sin())
            .collect()
    }

    /// Uniform noise in [-amp, amp].
    fn noise(amp: f64, n: usize) -> Vec<f64> {
        let mut state = 0x2545F491_4F6CDD1Du64;
        (0..n)
            .map(|_| {
                state = state.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
                amp * ((state >> 11) as f64 / (1u64 << 53) as f64 * 2.0 - 1.0)
            })
            .collect()
    }

    #[test]
    fn clean_sine_reports_no_clipping_and_true_peak() {
        let r = assess(&sine(220.0, 0.5, 1.0), SR);
        assert_eq!(r.clipped_pct, 0.0);
        assert!((r.peak_dbfs - 20.0 * 0.5f64.log10()).abs() < 0.1, "{}", r.peak_dbfs);
    }

    #[test]
    fn clamped_sine_reports_clipping() {
        let s: Vec<f64> = sine(220.0, 1.4, 1.0)
            .into_iter()
            .map(|v| v.clamp(-CLIP_LEVEL, CLIP_LEVEL))
            .collect();
        let r = assess(&s, SR);
        assert!(r.clipped_pct > 20.0, "{}", r.clipped_pct);
        assert!(r.peak_dbfs > -0.01);
    }

    #[test]
    fn snr_estimate_tracks_known_speech_over_floor_ratio() {
        // 2 s of floor noise with a 0.8 s burst in the middle.
        let n = 2 * SR as usize;
        let mut s = noise(0.01, n);
        let burst = sine(180.0, 0.5, 0.8);
        let at = SR as usize / 2;
        for (i, v) in burst.iter().enumerate() {
            s[at + i] += v;
        }
        let noise_rms = 0.01 / 3.0f64.sqrt();
        let true_db = 20.0 * ((0.5 / 2.0f64.sqrt()) / noise_rms).log10();
        let got = assess(&s, SR).est_snr_db.unwrap();
        assert!((got - true_db).abs() < 6.0, "got {got}, true {true_db}");
    }

    #[test]
    fn silence_yields_floor_peak_and_no_snr() {
        let r = assess(&vec![0.0; SR as usize], SR);
        assert_eq!(r.peak_dbfs, PEAK_FLOOR_DBFS);
        assert_eq!(r.clipped_pct, 0.0);
        assert_eq!(r.est_snr_db, None);
    }

    #[test]
    fn short_file_has_no_snr_estimate() {
        let r = assess(&sine(220.0, 0.5, 0.05), SR);
        assert_eq!(r.est_snr_db, None);
    }

    #[test]
    fn speech_with_silent_pauses_caps_the_estimate() {
        let mut s = vec![0.0; 2 * SR as usize];
        let burst = sine(180.0, 0.5, 0.8);
        for (i, v) in burst.iter().enumerate() {
            s[SR as usize / 2 + i] = *v;
        }
        assert_eq!(assess(&s, SR).est_snr_db, Some(SNR_CAP_DB));
    }
}
