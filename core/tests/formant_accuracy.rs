//! Formant tracking against synthetic vowels with known resonances.

mod common;

use common::*;
use openphon_core::formant::{
    FormantParams, FormantTrack, MAX_BANDWIDTH_HZ, resample, track_formants,
};

const BANDWIDTHS: [f64; 4] = [80.0, 100.0, 140.0, 180.0];

/// Speaker group: F0, Praat-style ceiling and F1-F4 per vowel, after
/// Hillenbrand et al. (1995) means with F4 added.
struct Group {
    name: &'static str,
    f0: f64,
    ceiling: f64,
    vowels: [(&'static str, [f64; 4]); 6],
}

const GROUPS: [Group; 3] = [
    Group {
        name: "men",
        f0: 120.0,
        ceiling: 5000.0,
        vowels: [
            ("i", [342.0, 2322.0, 3000.0, 3657.0]),
            ("e", [476.0, 2089.0, 2691.0, 3600.0]),
            ("a", [768.0, 1333.0, 2522.0, 3400.0]),
            ("o", [497.0, 910.0, 2459.0, 3300.0]),
            ("u", [378.0, 997.0, 2343.0, 3300.0]),
            ("ae", [588.0, 1952.0, 2601.0, 3500.0]),
        ],
    },
    Group {
        name: "women",
        f0: 220.0,
        ceiling: 5500.0,
        vowels: [
            ("i", [437.0, 2761.0, 3372.0, 4100.0]),
            ("e", [536.0, 2530.0, 3047.0, 4000.0]),
            ("a", [936.0, 1551.0, 2815.0, 4000.0]),
            ("o", [555.0, 1035.0, 2828.0, 3900.0]),
            ("u", [459.0, 1105.0, 2735.0, 3900.0]),
            ("ae", [669.0, 2349.0, 2972.0, 4000.0]),
        ],
    },
    Group {
        name: "children",
        f0: 300.0,
        ceiling: 8000.0,
        vowels: [
            ("i", [452.0, 3081.0, 3702.0, 4600.0]),
            ("e", [564.0, 2656.0, 3323.0, 4500.0]),
            ("a", [1002.0, 1688.0, 2950.0, 4400.0]),
            ("o", [597.0, 1137.0, 2987.0, 4300.0]),
            ("u", [494.0, 1345.0, 2988.0, 4300.0]),
            ("ae", [749.0, 2501.0, 3289.0, 4500.0]),
        ],
    },
];

fn resonances(f: &[f64; 4], bw: &[f64; 4]) -> Vec<(f64, f64)> {
    f.iter().copied().zip(bw.iter().copied()).collect()
}

fn params(ceiling_hz: f64) -> FormantParams {
    FormantParams {
        ceiling_hz,
        ..Default::default()
    }
}

/// With the bandwidth filter on, which drops the wide poles of a fit with more
/// poles than resonances.
fn filtered(ceiling_hz: f64) -> FormantParams {
    FormantParams {
        max_bandwidth_hz: MAX_BANDWIDTH_HZ,
        ..params(ceiling_hz)
    }
}

/// Median of formant `slot` over frames centred in `[t0, t1]`, and the
/// fraction of those frames that lack the slot.
fn slot_median(t: &FormantTrack, slot: usize, t0: f64, t1: f64) -> (f64, f64) {
    let frames: Vec<_> = t
        .frames
        .iter()
        .filter(|f| f.time_s >= t0 && f.time_s <= t1)
        .collect();
    assert!(!frames.is_empty());
    let values: Vec<f64> = frames
        .iter()
        .filter_map(|f| f.formants_hz.get(slot).copied())
        .collect();
    let missing = 1.0 - values.len() as f64 / frames.len() as f64;
    (
        if values.is_empty() {
            f64::NAN
        } else {
            median(&values)
        },
        missing,
    )
}

fn bandwidth_median(t: &FormantTrack, slot: usize, t0: f64, t1: f64) -> f64 {
    let values: Vec<f64> = t
        .frames
        .iter()
        .filter(|f| f.time_s >= t0 && f.time_s <= t1)
        .filter_map(|f| f.bandwidths_hz.get(slot).copied())
        .collect();
    median(&values)
}

#[test]
fn vowel_space_is_recovered_for_three_speaker_groups() {
    let tolerance = [90.0, 100.0, 130.0];
    for sr in [16000, 44100] {
        for g in &GROUPS {
            for (vowel, f) in &g.vowels {
                let x = periodic_vowel(g.f0, sr, 0.6, &resonances(f, &BANDWIDTHS));
                let t = track_formants(&x, sr, &filtered(g.ceiling));
                for slot in 0..3 {
                    let (got, missing) = slot_median(&t, slot, 0.1, 0.5);
                    let err = got - f[slot];
                    assert!(
                        missing == 0.0,
                        "{} /{vowel}/ at {sr}: F{} missing on {missing}",
                        g.name,
                        slot + 1
                    );
                    assert!(
                        err.abs() <= tolerance[slot],
                        "{} /{vowel}/ at {sr}: F{} {got:.0} vs {}",
                        g.name,
                        slot + 1,
                        f[slot]
                    );
                }
            }
        }
    }
}

#[test]
fn telephone_band_vowels_keep_f1_and_f2() {
    // 8 kHz audio is resampled up to 10 kHz: F1 and F2 must survive.
    let g = &GROUPS[0];
    for (vowel, f) in &g.vowels {
        let x = periodic_vowel(g.f0, 8000, 0.6, &resonances(f, &BANDWIDTHS));
        let t = track_formants(&x, 8000, &params(g.ceiling));
        for slot in 0..2 {
            let (got, missing) = slot_median(&t, slot, 0.1, 0.5);
            assert!(
                missing == 0.0,
                "/{vowel}/: F{} missing on {missing}",
                slot + 1
            );
            assert!(
                (got - f[slot]).abs() <= 100.0,
                "/{vowel}/: F{} {got:.0} vs {}",
                slot + 1,
                f[slot]
            );
        }
    }
}

#[test]
fn bandwidth_estimates_rise_with_true_bandwidth() {
    let f = [768.0, 1333.0, 2522.0, 3400.0];
    let mut previous = 0.0;
    for b1 in [50.0, 80.0, 150.0, 300.0] {
        let bw = [b1, b1 + 20.0, b1 + 60.0, b1 + 100.0];
        let x = periodic_vowel(120.0, 16000, 0.6, &resonances(&f, &bw));
        let t = track_formants(&x, 16000, &params(5000.0));
        let got = bandwidth_median(&t, 0, 0.1, 0.5);
        assert!(
            got > previous,
            "B1 {got:.0} for {b1} not above {previous:.0}"
        );
        assert!(
            got >= 0.9 * b1 && got <= 2.0 * b1,
            "B1 {got:.0} for truth {b1}"
        );
        previous = got;
    }
}

#[test]
fn frames_are_ordered_and_bounded_for_every_setting() {
    let sr = 22050;
    let signals = [
        periodic_vowel(140.0, sr, 0.5, &VOWEL_A),
        add_noise(&periodic_vowel(240.0, sr, 0.5, &VOWEL_A), 5.0, 2),
        scale_to_peak(&white_noise(sr as usize / 2, 4), 0.5),
        sine(1000.0, 0.5, sr, 0.5),
    ];
    for x in &signals {
        for max_formants in 3..=6 {
            for ceiling in [3000.0, 5000.0, 5500.0, 8000.0, 11000.0] {
                let p = FormantParams {
                    max_formants,
                    ceiling_hz: ceiling,
                    ..Default::default()
                };
                let t = track_formants(x, sr, &p);
                assert!(!t.frames.is_empty());
                for w in t.frames.windows(2) {
                    assert!(w[1].time_s > w[0].time_s);
                }
                for fr in &t.frames {
                    assert!(fr.formants_hz.len() <= max_formants);
                    assert_eq!(fr.formants_hz.len(), fr.bandwidths_hz.len());
                    assert!(fr.formants_hz.windows(2).all(|w| w[0] <= w[1]));
                    for (f, b) in fr.formants_hz.iter().zip(&fr.bandwidths_hz) {
                        assert!(
                            *f > 50.0 && *f < ceiling - 50.0,
                            "{f} with ceiling {ceiling}"
                        );
                        assert!(*b >= 0.0 && *b <= p.max_bandwidth_hz, "bandwidth {b}");
                    }
                }
            }
        }
    }
}

#[test]
fn gain_and_polarity_leave_formants_unchanged() {
    let sr = 44100;
    let x = add_noise(&periodic_vowel(140.0, sr, 0.6, &VOWEL_A), 25.0, 5);
    let base = track_formants(&x, sr, &params(5000.0));
    let compare = |y: &[f64], tol: f64, what: &str| {
        let t = track_formants(y, sr, &params(5000.0));
        assert_eq!(t.frames.len(), base.frames.len());
        for (a, b) in t.frames.iter().zip(&base.frames) {
            assert_eq!(a.formants_hz.len(), b.formants_hz.len(), "{what}");
            for (u, v) in a.formants_hz.iter().zip(&b.formants_hz) {
                assert!((u - v).abs() <= tol, "{what}: {u} vs {v}");
            }
            for (u, v) in a.bandwidths_hz.iter().zip(&b.bandwidths_hz) {
                assert!((u - v).abs() <= tol, "{what}: bandwidth {u} vs {v}");
            }
        }
    };
    for gain in [1e-3, 0.1, 1.9] {
        let y: Vec<f64> = x.iter().map(|v| v * gain).collect();
        compare(&y, 0.01, &format!("gain {gain}"));
    }
    let inverted: Vec<f64> = x.iter().map(|v| -v).collect();
    compare(&inverted, 0.0, "polarity");
}

#[test]
fn sample_rate_does_not_change_formants() {
    // One 48 kHz vowel, resampled: resonators synthesized at each rate would
    // differ by tens of Hz in F2.
    let f = [700.0, 1220.0, 2600.0, 3500.0];
    let x48 = periodic_vowel(140.0, 48000, 0.6, &resonances(&f, &BANDWIDTHS));
    let mut medians = Vec::new();
    for sr in [16000, 22050, 44100, 48000] {
        let x = resample(&x48, 48000.0, sr as f64);
        let t = track_formants(&x, sr, &params(5000.0));
        medians.push([0, 1, 2].map(|s| slot_median(&t, s, 0.1, 0.5).0));
    }
    for slot in 0..3 {
        let values: Vec<f64> = medians.iter().map(|m| m[slot]).collect();
        let spread = values.iter().cloned().fold(f64::MIN, f64::max)
            - values.iter().cloned().fold(f64::MAX, f64::min);
        assert!(spread < 1.0, "F{}: {values:?}", slot + 1);
    }
}

#[test]
fn leading_silence_shifts_formant_frames() {
    // The 10 ms hop is 160 input samples and 100 samples of the 10 kHz
    // analysis signal.
    let sr = 16000;
    let x = add_noise(&periodic_vowel(140.0, sr, 0.6, &VOWEL_A), 25.0, 5);
    let base = track_formants(&x, sr, &params(5000.0));
    for k in [1usize, 7] {
        let mut y = vec![0.0; 160 * k];
        y.extend_from_slice(&x);
        let t = track_formants(&y, sr, &params(5000.0));
        assert_eq!(t.frames.len(), base.frames.len() + k);
        for (a, b) in t.frames[k..].iter().zip(&base.frames) {
            assert!((a.time_s - b.time_s - 0.01 * k as f64).abs() < 1e-9);
            assert_eq!(a.formants_hz.len(), b.formants_hz.len());
            for (u, v) in a.formants_hz.iter().zip(&b.formants_hz) {
                assert!((u - v).abs() < 1e-3, "{u} vs {v} after {k} hops");
            }
        }
    }
}

#[test]
fn f2_change_is_placed_at_the_vowel_boundary() {
    for sr in [16000, 44100] {
        let mut x = periodic_vowel(
            120.0,
            sr,
            0.5,
            &resonances(&[497.0, 910.0, 2459.0, 3300.0], &BANDWIDTHS),
        );
        x.extend(periodic_vowel(
            120.0,
            sr,
            0.5,
            &resonances(&[476.0, 2089.0, 2691.0, 3600.0], &BANDWIDTHS),
        ));
        let t = track_formants(&x, sr, &params(5000.0));
        let f2: Vec<(f64, f64)> = t
            .frames
            .iter()
            .filter_map(|f| f.formants_hz.get(1).map(|v| (f.time_s, *v)))
            .collect();
        let crossings: Vec<f64> = f2
            .windows(2)
            .filter(|w| w[0].1 < 1500.0 && w[1].1 >= 1500.0)
            .map(|w| w[0].0 + (1500.0 - w[0].1) / (w[1].1 - w[0].1) * (w[1].0 - w[0].0))
            .collect();
        assert_eq!(crossings.len(), 1, "{sr}: {crossings:?}");
        assert!(
            (crossings[0] - 0.5).abs() < 0.015,
            "{sr}: crossing at {}",
            crossings[0]
        );
    }
}

#[test]
fn formant_settings_that_fit_the_voice_agree() {
    let f = [768.0, 1333.0, 2522.0, 3400.0];
    let x = periodic_vowel(120.0, 22050, 0.6, &resonances(&f, &BANDWIDTHS));
    for (max_formants, ceiling) in [(4, 4500.0), (5, 5000.0), (5, 5500.0), (6, 6000.0)] {
        let p = FormantParams {
            max_formants,
            ..filtered(ceiling)
        };
        let t = track_formants(&x, 22050, &p);
        for slot in 0..2 {
            let (got, missing) = slot_median(&t, slot, 0.1, 0.5);
            assert!(missing == 0.0);
            assert!(
                (got - f[slot]).abs() <= 90.0,
                "{max_formants} formants up to {ceiling}: F{} {got:.0}",
                slot + 1
            );
        }
    }
}
