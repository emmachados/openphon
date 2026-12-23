//! Every analysis on degenerate audio: no panic and no non-finite value.

mod common;

use common::*;
use openphon_core::{formant, intensity, pitch, quality, spectral, spectrogram, voice_quality};

fn degenerate_inputs() -> Vec<(&'static str, Vec<f64>, u32)> {
    vec![
        ("empty", vec![], 44100),
        ("one sample", vec![0.3], 44100),
        (
            "ten samples",
            sine(200.0, 0.5, 44100, 10.0 / 44100.0),
            44100,
        ),
        (
            "shorter than a pitch frame",
            sine(200.0, 0.5, 44100, 0.02),
            44100,
        ),
        ("silence", vec![0.0; 16000], 16000),
        ("constant", vec![0.5; 16000], 16000),
        (
            "full-scale square",
            (0..16000)
                .map(|i| if (i / 40) % 2 == 0 { 1.0 } else { -1.0 })
                .collect(),
            16000,
        ),
        ("subnormal", sine(200.0, 1e-310, 16000, 1.0), 16000),
        ("very low rate", sine(100.0, 0.5, 1000, 2.0), 1000),
        ("very high rate", sine(150.0, 0.5, 192000, 0.5), 192000),
    ]
}

#[test]
fn degenerate_audio_yields_finite_results() {
    for (name, x, sr) in degenerate_inputs() {
        let p = pitch::track_f0(&x, sr, &Default::default());
        assert!(
            p.f0_hz.iter().all(|f| f.is_finite() && *f >= 0.0),
            "{name}: pitch"
        );
        assert_eq!(p.f0_hz.len(), p.times_s.len());

        let f = formant::track_formants(&x, sr, &Default::default());
        for fr in &f.frames {
            assert!(
                fr.formants_hz
                    .iter()
                    .chain(&fr.bandwidths_hz)
                    .all(|v| v.is_finite()),
                "{name}: formants"
            );
        }

        let i = intensity::compute(&x, sr, &Default::default());
        assert!(i.db.iter().all(|v| v.is_finite()), "{name}: intensity");

        let r = voice_quality::analyze(&x, sr, &Default::default());
        for v in [
            r.mean_hnr_db,
            r.jitter_local,
            r.shimmer_local,
            r.median_f0_hz,
            r.mean_f0_hz,
            r.sd_f0_hz,
        ]
        .into_iter()
        .flatten()
        {
            assert!(v.is_finite(), "{name}: voice report {r:?}");
        }

        if let Some(m) = spectral::moments(&x, sr) {
            assert!(
                [m.cog_hz, m.sd_hz, m.skewness, m.kurtosis]
                    .iter()
                    .all(|v| v.is_finite()),
                "{name}: moments"
            );
        }

        let s = spectrogram::compute(&x, sr, &Default::default());
        assert!(
            s.values_db.iter().all(|v| v.is_finite()),
            "{name}: spectrogram"
        );
        assert_eq!(s.values_db.len(), s.n_frames * s.n_bins);

        let q = quality::assess(&x, sr);
        assert!(
            q.peak_dbfs.is_finite() && q.clipped_pct.is_finite(),
            "{name}: quality"
        );
    }
}

#[test]
fn settings_at_the_app_limits_run_on_ordinary_audio() {
    // Bounds from AnalysisSettings.validate in the app.
    for sr in [8000u32, 16000, 44100] {
        let x = periodic_vowel(220.0, sr, 0.5, &VOWEL_A);
        for (lo, hi) in [(30.0, 60.0), (30.0, 2000.0), (799.0, 800.0)] {
            let p = pitch::F0Params {
                f0_min_hz: lo,
                f0_max_hz: hi,
                ..Default::default()
            };
            let t = pitch::track_f0(&x, sr, &p);
            assert!(t.f0_hz.iter().all(|f| *f == 0.0 || (*f >= lo && *f <= hi)));
            voice_quality::analyze(&x, sr, &p);
        }
        for step in [0.001, 0.1] {
            pitch::track_f0(
                &x,
                sr,
                &pitch::F0Params {
                    time_step_s: step,
                    ..Default::default()
                },
            );
            intensity::compute(
                &x,
                sr,
                &intensity::IntensityParams {
                    time_step_s: step,
                    ..Default::default()
                },
            );
            formant::track_formants(
                &x,
                sr,
                &formant::FormantParams {
                    time_step_s: step,
                    ..Default::default()
                },
            );
        }
        for ceiling in [3000.0, 11000.0] {
            for max_formants in [3, 6] {
                let p = formant::FormantParams {
                    ceiling_hz: ceiling,
                    max_formants,
                    ..Default::default()
                };
                assert!(!formant::track_formants(&x, sr, &p).frames.is_empty());
            }
        }
        for min_pitch_hz in [30.0, 600.0] {
            let p = intensity::IntensityParams {
                min_pitch_hz,
                ..Default::default()
            };
            assert!(!intensity::compute(&x, sr, &p).db.is_empty());
        }
    }
}

#[test]
fn a_non_finite_sample_stays_local() {
    let sr = 16000;
    for bad in [f64::INFINITY, f64::NEG_INFINITY, f64::NAN] {
        let mut x = periodic_vowel(200.0, sr, 1.0, &VOWEL_A);
        x[8000] = bad;
        let t = pitch::track_f0(&x, sr, &Default::default());
        let early: Vec<f64> = t
            .times_s
            .iter()
            .zip(&t.f0_hz)
            .filter(|(time, _)| **time < 0.4)
            .map(|p| *p.1)
            .collect();
        assert!(
            early.iter().all(|f| *f > 0.0),
            "{bad}: voicing lost away from the sample"
        );
        let s = spectrogram::compute(&x, sr, &Default::default());
        assert!(
            s.values_db.iter().all(|v| v.is_finite()),
            "{bad}: spectrogram"
        );
        let i = intensity::compute(&x, sr, &Default::default());
        assert!(i.db.iter().all(|v| v.is_finite()), "{bad}: intensity");
        let f = formant::track_formants(&x, sr, &Default::default());
        assert!(
            f.frames
                .iter()
                .filter(|fr| fr.time_s < 0.4)
                .all(|fr| !fr.formants_hz.is_empty()),
            "{bad}: formants lost away from the sample"
        );
        let m = spectral::moments(&x, sr).expect("moments");
        assert!(
            m.cog_hz.is_finite() && m.kurtosis.is_finite(),
            "{bad}: moments"
        );
        let v = voice_quality::analyze(&x, sr, &Default::default());
        assert!(v.n_periods > 150, "{bad}: {} periods", v.n_periods);
        assert!(v.mean_hnr_db.is_some_and(f64::is_finite), "{bad}: HNR");
    }
}
