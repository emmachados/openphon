//! Writes openphon's tracks as CSV for the validation scripts.
//!
//! Usage: tracks_csv <file.wav> <out_dir> [raw]
//!
//! Writes <stem>.pitch.csv (time_s,f0_hz; 0 = unvoiced) and
//! <stem>.formant.csv (time_s,f1_hz..f5_hz,b1_hz..b5_hz; 0 = missing), with
//! the columns of validation/generate_references.py. `raw` leaves the
//! bandwidth filter off.
//!
//! `OPENPHON_UNVOICED_COST` and `OPENPHON_SILENCE_THRESHOLD` override the
//! pitch tracker's defaults.

use openphon_core::{formant, pitch, wav};
use std::fmt::Write as _;
use std::path::Path;

fn main() {
    let mut args = std::env::args().skip(1);
    let path = args.next().expect("usage: tracks_csv <file.wav> <out_dir>");
    // `--params` prints the settings in use, for the validation reports.
    if path == "--params" {
        let mut p = pitch::F0Params::default();
        let overridden = apply_overrides(&mut p);
        println!(
            "{{\"unvoiced_cost\":{},\"unvoiced_cost_overridden\":{},\
             \"f0_min_hz\":{},\"f0_max_hz\":{},\"time_step_s\":{},\
             \"threshold\":{},\"silence_threshold\":{},\
             \"formant_max_bandwidth_hz\":{},\"crate_version\":\"{}\"}}",
            p.unvoiced_cost,
            overridden,
            p.f0_min_hz,
            p.f0_max_hz,
            p.time_step_s,
            p.threshold,
            p.silence_threshold,
            formant::MAX_BANDWIDTH_HZ,
            env!("CARGO_PKG_VERSION")
        );
        return;
    }
    let out_dir = args.next().expect("usage: tracks_csv <file.wav> <out_dir>");
    let stem = Path::new(&path)
        .file_stem()
        .expect("input must be a file")
        .to_string_lossy()
        .to_string();
    let w = wav::WavData::from_file(&path).unwrap();

    let mut pparams = pitch::F0Params::default();
    apply_overrides(&mut pparams);
    let t = pitch::track_f0(&w.samples, w.sample_rate, &pparams);
    let mut csv = String::from("time_s,f0_hz\n");
    for (time, f0) in t.times_s.iter().zip(&t.f0_hz) {
        writeln!(csv, "{time:.6},{f0:.3}").unwrap();
    }
    std::fs::write(format!("{out_dir}/{stem}.pitch.csv"), csv).unwrap();

    let raw = args.next().as_deref() == Some("raw");
    let mut fparams = formant::FormantParams::default();
    if !raw {
        fparams.max_bandwidth_hz = formant::MAX_BANDWIDTH_HZ;
    }
    let ft = formant::track_formants(&w.samples, w.sample_rate, &fparams);
    // Five columns: a spurious pole can take the label F3 and leave the real
    // one in F4.
    let n_cols = 5;
    let mut csv = String::from("time_s");
    for i in 1..=n_cols {
        write!(csv, ",f{i}_hz").unwrap();
    }
    for i in 1..=n_cols {
        write!(csv, ",b{i}_hz").unwrap();
    }
    csv.push('\n');
    for fr in &ft.frames {
        let get = |i: usize| fr.formants_hz.get(i).copied().unwrap_or(0.0);
        write!(csv, "{:.6}", fr.time_s).unwrap();
        for i in 0..n_cols {
            write!(csv, ",{:.3}", get(i)).unwrap();
        }
        for i in 0..n_cols {
            write!(csv, ",{}", fr.bandwidths_hz.get(i).copied().unwrap_or(0.0)).unwrap();
        }
        csv.push('\n');
    }
    std::fs::write(format!("{out_dir}/{stem}.formant.csv"), csv).unwrap();
}

/// Applies `OPENPHON_UNVOICED_COST` and `OPENPHON_SILENCE_THRESHOLD`;
/// returns whether either was set.
fn apply_overrides(p: &mut pitch::F0Params) -> bool {
    let mut overridden = false;
    for (name, field) in [
        ("OPENPHON_UNVOICED_COST", &mut p.unvoiced_cost),
        ("OPENPHON_SILENCE_THRESHOLD", &mut p.silence_threshold),
    ] {
        if let Ok(v) = std::env::var(name) {
            *field = v
                .parse()
                .unwrap_or_else(|_| panic!("{name} is not a number: {v:?}"));
            overridden = true;
        }
    }
    overridden
}
