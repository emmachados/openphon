//! Pitch-edit sidecars: text round trips and the frames that edits land on.

use openphon_core::pitch::{F0Params, F0Track};
use openphon_core::pitch_edits::{PitchEdits, sidecar_path};
use proptest::prelude::*;
use proptest::test_runner::RngSeed;

fn config(cases: u32) -> ProptestConfig {
    ProptestConfig {
        cases,
        rng_seed: RngSeed::Fixed(0x0f70_656e_7065_640a),
        failure_persistence: None,
        ..ProptestConfig::default()
    }
}

fn track(t0: f64, step: f64, f0: &[f64]) -> F0Track {
    F0Track {
        times_s: (0..f0.len()).map(|k| t0 + k as f64 * step).collect(),
        f0_hz: f0.to_vec(),
    }
}

fn edits(times_s: Vec<f64>, f0_hz: Vec<f64>) -> PitchEdits {
    PitchEdits {
        time_step_s: 0.01,
        f0_min_hz: 75.0,
        f0_max_hz: 600.0,
        times_s,
        f0_hz,
    }
}

fn header() -> &'static str {
    "# openphon pitch edits 1; time_step_s=0.01; f0_min_hz=75; f0_max_hz=600\ntime_s,f0_hz\n"
}

proptest! {
    #![proptest_config(config(128))]

    #[test]
    fn text_round_trip_keeps_settings_and_rows(
        step in 1e-4..0.1f64,
        lo in 10.0..200.0f64,
        hi in 200.0..2000.0f64,
        rows in prop::collection::vec((0.0..1000.0f64, prop_oneof![Just(0.0f64), 0.0..2000.0]), 0..30),
    ) {
        let e = PitchEdits {
            time_step_s: step,
            f0_min_hz: lo,
            f0_max_hz: hi,
            times_s: rows.iter().map(|r| r.0).collect(),
            f0_hz: rows.iter().map(|r| r.1).collect(),
        };
        let text = e.to_text();
        let back = PitchEdits::parse(&text).unwrap();
        prop_assert_eq!(back.time_step_s, step);
        prop_assert_eq!(back.f0_min_hz, lo);
        prop_assert_eq!(back.f0_max_hz, hi);
        prop_assert_eq!(back.times_s.len(), rows.len());
        // Rows are written with 6 and 3 decimals.
        for (i, (t, f)) in rows.iter().enumerate() {
            prop_assert!((back.times_s[i] - t).abs() <= 5e-7 + 1e-12 * t.abs());
            prop_assert!((back.f0_hz[i] - f).abs() <= 5e-4 + 1e-12 * f.abs());
        }
        let params = F0Params { time_step_s: step, f0_min_hz: lo, f0_max_hz: hi, ..Default::default() };
        prop_assert!(back.matches(&params));
        prop_assert_eq!(back.to_text(), text);
    }

    #[test]
    fn application_follows_the_nearest_frame_rule(
        t0 in 0.0..0.5f64,
        step in 0.001..0.05f64,
        n in 1usize..40,
        targets in prop::collection::vec((-0.2..1.2f64, 0.0..500.0f64), 0..20),
    ) {
        let original: Vec<f64> = (0..n).map(|k| 100.0 + k as f64).collect();
        let mut tr = track(t0, step, &original);
        let span = (n - 1) as f64 * step;
        let e = PitchEdits {
            time_step_s: step,
            ..edits(
                targets.iter().map(|(u, _)| t0 + u * (span + step)).collect(),
                targets.iter().map(|(_, f)| *f).collect(),
            )
        };
        let mask = e.apply(&mut tr);
        prop_assert_eq!(mask.len(), n);
        prop_assert_eq!(&tr.times_s, &track(t0, step, &original).times_s);
        let mut expected = original.clone();
        let mut landed = vec![false; n];
        for (t, f) in e.times_s.iter().zip(&e.f0_hz) {
            // Nearest frame, unless the edit is over half a step outside.
            let k = ((t - t0) / step).round();
            if k >= 0.0 && (k as usize) < n {
                expected[k as usize] = *f;
                landed[k as usize] = true;
            }
        }
        prop_assert_eq!(&mask, &landed);
        prop_assert_eq!(&tr.f0_hz, &expected);
        // Applying the same edits again changes nothing.
        let again = e.apply(&mut tr);
        prop_assert_eq!(&again, &mask);
        prop_assert_eq!(&tr.f0_hz, &expected);
    }
}

#[test]
fn edits_outside_the_track_are_ignored() {
    let mut tr = track(1.0, 0.01, &[100.0, 110.0, 120.0]);
    let e = edits(vec![0.98, 0.9949, 1.0251, 1.04, -5.0, 99.0], vec![1.0; 6]);
    assert_eq!(e.apply(&mut tr), vec![false; 3]);
    assert_eq!(tr.f0_hz, vec![100.0, 110.0, 120.0]);
    let e = edits(vec![0.9951, 1.0249], vec![1.0, 2.0]);
    assert_eq!(e.apply(&mut tr), vec![true, false, true]);
    assert_eq!(tr.f0_hz, vec![1.0, 110.0, 2.0]);
}

#[test]
fn edit_half_way_between_frames_lands_on_exactly_one() {
    // Binary-exact times: 0.375 is exactly half way between 0.25 and 0.5.
    let mut tr = track(0.0, 0.25, &[100.0; 4]);
    let mask = edits(vec![0.375], vec![200.0]).apply(&mut tr);
    assert_eq!(mask.iter().filter(|&&m| m).count(), 1, "{mask:?}");
    assert!(mask[1] || mask[2]);
}

#[test]
fn single_frame_track_uses_the_edit_files_step() {
    let mut tr = track(0.5, 0.01, &[150.0]);
    let e = edits(vec![0.504, 0.4955], vec![0.0, 0.0]);
    assert_eq!(e.apply(&mut tr), vec![true]);
    assert_eq!(tr.f0_hz, vec![0.0]);
    let mut tr = track(0.5, 0.01, &[150.0]);
    assert_eq!(
        edits(vec![0.506, 0.494], vec![0.0, 0.0]).apply(&mut tr),
        vec![false]
    );
    let mut empty = track(0.0, 0.01, &[]);
    assert!(edits(vec![0.0], vec![1.0]).apply(&mut empty).is_empty());
}

#[test]
fn irregular_frames_need_an_edit_within_half_a_step() {
    // The step is read from the first two frames (10 ms). An edit at 20 ms
    // rounds to frame 2, which sits at 50 ms.
    let mut tr = F0Track {
        times_s: vec![0.0, 0.01, 0.05],
        f0_hz: vec![100.0; 3],
    };
    let mask = edits(vec![0.02], vec![200.0]).apply(&mut tr);
    assert_eq!(mask, vec![false; 3]);
    assert_eq!(tr.f0_hz, vec![100.0; 3]);
}

#[test]
fn later_edit_of_the_same_frame_wins() {
    let mut tr = track(0.0, 0.01, &[100.0, 100.0]);
    edits(vec![0.01, 0.011], vec![200.0, 0.0]).apply(&mut tr);
    assert_eq!(tr.f0_hz, vec![100.0, 0.0]);
}

#[test]
fn settings_match_within_relative_float_noise_only() {
    let e = edits(vec![], vec![]);
    let p = |step: f64, lo: f64, hi: f64| F0Params {
        time_step_s: step,
        f0_min_hz: lo,
        f0_max_hz: hi,
        ..Default::default()
    };
    // Values read back from text or computed differ in the last bits.
    assert!(e.matches(&p(0.1 - 0.09, 75.0, 600.0)));
    assert!(e.matches(&p(0.01, 75.0 * (1.0 + 1e-12), 600.0 * (1.0 + 1e-12))));
    assert!(!e.matches(&p(0.01, 75.0, 600.0 * (1.0 + 1e-6))));
    assert!(!e.matches(&p(0.0101, 75.0, 600.0)));
    assert!(!e.matches(&p(0.01, 76.0, 600.0)));
}

#[test]
fn parser_accepts_crlf_blank_lines_and_unknown_settings() {
    let text = "# openphon pitch edits 1; f0_max_hz=600;  extra=3 ; time_step_s=0.01; f0_min_hz=75\r\n\r\n\
                time_s,f0_hz\r\n 0.100000 , 120.500 \r\n\r\n0.2,0\r\n";
    let e = PitchEdits::parse(text).unwrap();
    assert_eq!(e.times_s, vec![0.1, 0.2]);
    assert_eq!(e.f0_hz, vec![120.5, 0.0]);
    assert_eq!(
        (e.time_step_s, e.f0_min_hz, e.f0_max_hz),
        (0.01, 75.0, 600.0)
    );
}

#[test]
fn parser_rejects_each_malformation_with_a_reason() {
    let err = |s: &str| PitchEdits::parse(s).unwrap_err();
    assert!(err("").contains("empty"));
    assert!(err("# openphon pitch edits 2; time_step_s=0.01\n").contains("version 1"));
    assert!(err("# openphon pitch edits 1; time_step_s\n").contains("malformed setting"));
    assert!(
        err("# openphon pitch edits 1; time_step_s=fast\n").contains("time_step_s is not a number")
    );
    assert!(
        err("# openphon pitch edits 1; time_step_s=0.01; f0_min_hz=75; f0_max_hz=600\n")
            .contains("column header")
    );
    assert!(err(&format!("{}0.1\n", header())).contains("row 1: expected two columns"));
    assert!(err(&format!("{}0.1,100\nnow,100\n", header())).contains("row 2: bad time"));
    assert!(err(&format!("{}0.1,high\n", header())).contains("row 1: bad F0"));
    for row in ["inf,100", "NaN,100", "0.1,inf", "0.1,NaN", "0.1,-0.5"] {
        assert!(
            err(&format!("{}{row}\n", header())).contains("out of range"),
            "{row}"
        );
    }
    for missing in ["time_step_s", "f0_min_hz", "f0_max_hz"] {
        let line = "# openphon pitch edits 1; time_step_s=0.01; f0_min_hz=75; f0_max_hz=600"
            .replace(&format!("{missing}="), "other=");
        assert!(err(&format!("{line}\ntime_s,f0_hz\n")).contains(&format!("missing {missing}")));
    }
}

#[test]
fn files_round_trip_and_errors_name_the_path() {
    let dir =
        std::env::temp_dir().join(format!("openphon_pitch_edits_props_{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("take.pitchedits.csv");
    let e = edits(vec![0.125, 0.135], vec![210.0, 0.0]);
    std::fs::write(&path, e.to_text()).unwrap();
    assert_eq!(PitchEdits::parse_file(path.to_str().unwrap()).unwrap(), e);
    std::fs::write(&path, "nonsense").unwrap();
    let msg = PitchEdits::parse_file(path.to_str().unwrap()).unwrap_err();
    assert!(
        msg.contains("take.pitchedits.csv") && msg.contains("version 1"),
        "{msg}"
    );
    std::fs::remove_file(&path).ok();
    let msg = PitchEdits::parse_file(dir.join("absent.csv").to_str().unwrap()).unwrap_err();
    assert!(msg.contains("absent.csv"), "{msg}");
    std::fs::remove_dir(&dir).ok();
}

#[test]
fn sidecar_replaces_only_the_last_extension() {
    assert_eq!(sidecar_path("rec.wav"), "rec.pitchedits.csv");
    assert_eq!(
        sidecar_path("a/b.c/take.v2.WAV"),
        "a/b.c/take.v2.pitchedits.csv"
    );
    assert_eq!(sidecar_path("noext"), "noext.pitchedits.csv");
}
