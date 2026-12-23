//! Waveform envelope: bucket b holds the samples whose times i / sr lie in [t0
//! + b d, t0 + (b + 1) d), d = (t1 - t0) / n. Times are dyadic, and the
//! expected buckets are computed in integers.

use openphon_core::waveform::min_max_envelope;
use proptest::prelude::*;
use proptest::test_runner::RngSeed;

fn config(cases: u32) -> ProptestConfig {
    ProptestConfig {
        cases,
        rng_seed: RngSeed::Fixed(0x0f70_656e_7761_7602),
        failure_persistence: None,
        ..ProptestConfig::default()
    }
}

fn ceil_div(num: i64, den: i64) -> i64 {
    -((-num).div_euclid(den))
}

/// Sample index range of bucket `b`; times are in sixteenths of a second.
fn expected_range(sr: i64, t0_16: i64, span_16: i64, n: i64, b: i64, len: i64) -> (i64, i64) {
    let den = 16 * n;
    let lo = ceil_div(sr * (t0_16 * n + b * span_16), den).max(0);
    let hi = ceil_div(sr * (t0_16 * n + (b + 1) * span_16), den).min(len);
    (lo, hi)
}

proptest! {
    #![proptest_config(config(256))]

    #[test]
    fn buckets_hold_exactly_the_samples_in_their_time_span(
        sr_log2 in 3u32..11,
        t0_16 in -16i64..48,
        span_16 in 1i64..64,
        n_log2 in 0u32..7,
        values in prop::collection::vec(-1.0f64..1.0, 0..400),
    ) {
        let sr = 1i64 << sr_log2;
        let n = 1i64 << n_log2;
        let len = values.len() as i64;
        let (mins, maxs) = min_max_envelope(
            &values,
            sr as u32,
            t0_16 as f64 / 16.0,
            (t0_16 + span_16) as f64 / 16.0,
            n as usize,
        );
        prop_assert_eq!(mins.len(), n as usize);
        prop_assert_eq!(maxs.len(), n as usize);
        for b in 0..n {
            let (lo, hi) = expected_range(sr, t0_16, span_16, n, b, len);
            let (want_min, want_max) = if lo >= hi {
                (0.0f32, 0.0f32)
            } else {
                let s = &values[lo as usize..hi as usize];
                (
                    s.iter().copied().fold(f64::INFINITY, f64::min) as f32,
                    s.iter().copied().fold(f64::NEG_INFINITY, f64::max) as f32,
                )
            };
            prop_assert_eq!(mins[b as usize], want_min, "bucket {} min", b);
            prop_assert_eq!(maxs[b as usize], want_max, "bucket {} max", b);
        }
    }

    #[test]
    fn ramp_buckets_partition_the_covered_samples(
        sr_log2 in 3u32..11,
        t0_16 in 0i64..32,
        span_16 in 1i64..64,
        n_log2 in 0u32..7,
        len in 1usize..2000,
    ) {
        // samples[i] = i + 1: a bucket reports its first and last index plus
        // one, an empty one 0.
        let ramp: Vec<f64> = (0..len).map(|i| i as f64 + 1.0).collect();
        let sr = 1u32 << sr_log2;
        let n = 1usize << n_log2;
        let (mins, maxs) = min_max_envelope(
            &ramp,
            sr,
            t0_16 as f64 / 16.0,
            (t0_16 + span_16) as f64 / 16.0,
            n,
        );
        let mut next: Option<f32> = None;
        let mut covered = 0usize;
        for b in 0..n {
            if mins[b] == 0.0 && maxs[b] == 0.0 {
                continue;
            }
            prop_assert!(mins[b] <= maxs[b]);
            if let Some(expected) = next {
                prop_assert_eq!(mins[b], expected, "gap or overlap before bucket {}", b);
            }
            next = Some(maxs[b] + 1.0);
            covered += (maxs[b] - mins[b]) as usize + 1;
        }
        let first = (t0_16 as usize * sr as usize).div_ceil(16);
        let last = ((t0_16 + span_16) as usize * sr as usize).div_ceil(16).min(len);
        prop_assert_eq!(covered, last.saturating_sub(first));
    }
}

#[test]
fn zoomed_in_buckets_without_samples_are_zero() {
    // Buckets of a quarter of a sample period: three in four hold no sample.
    let s = vec![0.5f64; 8];
    let (mins, maxs) = min_max_envelope(&s, 4, 0.0, 1.0, 16);
    for b in 0..16 {
        let expect = if b % 4 == 0 { 0.5 } else { 0.0 };
        assert_eq!((mins[b], maxs[b]), (expect, expect), "bucket {b}");
    }
}

#[test]
fn degenerate_requests_are_all_zero() {
    let s = vec![0.25f64; 100];
    assert_eq!(min_max_envelope(&s, 100, 0.0, 1.0, 0), (vec![], vec![]));
    assert_eq!(
        min_max_envelope(&s, 100, 0.5, 0.5, 3),
        (vec![0.0; 3], vec![0.0; 3])
    );
    assert_eq!(
        min_max_envelope(&s, 100, 0.8, 0.2, 3),
        (vec![0.0; 3], vec![0.0; 3])
    );
    assert_eq!(
        min_max_envelope(&[], 100, 0.0, 1.0, 2),
        (vec![0.0; 2], vec![0.0; 2])
    );
}
