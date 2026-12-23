//! Command line for openphon's analyses, with the code and the defaults of the
//! app. Each subcommand writes CSV to stdout or to `--out FILE`.

mod measure;

use openphon_core::{
    formant, intensity, pitch, pitch_edits, spectrogram, textgrid, voice_quality, wav,
};
use std::collections::HashMap;
use std::fmt::Write as _;
use std::process::ExitCode;

const USAGE: &str = "openphon <command> [options] <file>

Commands:
  info <file.wav>                      summary: format, duration, F0, intensity
  pitch <file.wav>                     CSV time_s,f0_hz (0 = unvoiced)
      [--step S] [--floor HZ] [--ceiling HZ]
  intensity <file.wav>                 CSV time_s,intensity_db
      [--step S] [--min-pitch HZ]
  voice <file.wav>                     voice report (sustained vowels):
      [--step S] [--floor HZ]          mean HNR (dB), jitter/shimmer (local),
      [--ceiling HZ]                   period count, F0 median/mean/SD.
      [--ignore-pitch-edits]           Pitch edits apply to pulses
                                       and F0 as in measure, and
                                       add an f0_edited_frames row.
  formants <file.wav>                  CSV time_s,f1_hz..fN_hz (0 = missing)
      [--step S] [--max N] [--ceiling HZ] [--window S]
      [--pre-emphasis HZ]              --bandwidth-filter: discard formants
      [--bandwidth-filter] [--raw]     with a bandwidth over 400 Hz; those
                                       above move down a number (F3 -> F2)
                                       --raw: report every pole in band
                                       (the default, Praat burg-like)
      [--praat-grid]                   --praat-grid: frames where Praat's
                                       To Formant (burg) places them;
                                       --step 0 is then a quarter of the
                                       window
  spectrogram <file.wav>               CSV matrix: time_s, then one column
      [--window S] [--step S]          per frequency bin (header in Hz)
      [--max-freq HZ] [--pre-emphasis HZ]
  textgrid <file.TextGrid>             parse and summarize tiers
      [--write OUT]                    re-emit as long-form UTF-8 TextGrid
  measure <file.wav | dir>             CSV of per-interval measures over an
      [--textgrid FILE]                annotation (default: sibling
      [--tier NAME]                    <stem>.TextGrid; default tier: first
      [--all]                          interval tier). Labelled intervals
      [--step S] [--floor HZ]          only unless --all. Columns: label,
      [--ceiling HZ]                   times, duration, mean/median F0,
      [--formant-ceiling HZ]           F1..F3 at midpoint, mean intensity.
      [--max-formants N]
      [--min-pitch HZ] [--mid50]
      [--contour] [--moments]          Naming a point tier with --tier lists
      [--join TIER]                    its points instead: time, F0,
      [--rel-tier TIER]                intensity, F1..F3 at each point.
      [--ignore-pitch-edits]           --bandwidth-filter: as in formants.
      [--bandwidth-filter]             A sibling <stem>.pitchedits.csv
                                       from the app corrects F0 first and
                                       adds a final edited-frames column;
                                       --ignore-pitch-edits skips it.
                                       --step: time step of the F0,
                                       intensity and formant tracks.
                                       --formant-ceiling, --max-formants:
                                       as --ceiling and --max in formants.
                                       --min-pitch: as in intensity.
                                       --mid50: aggregate F0/intensity over
                                       the middle 50% of each interval.
                                       --contour: add F0/intensity at
                                       20/50/80% of the interval.
                                       --moments: add spectral moments
                                       (CoG, SD, skewness, kurtosis) over
                                       the middle 50% of each interval.
                                       --join: add the containing label
                                       from another interval tier.
                                       --rel-tier (point tiers): add the
                                       containing interval's label and the
                                       distances to its boundaries.
                                       Directory input: measure every WAV
                                       with a sibling TextGrid (adds a
                                       leading `file` column); exit status
                                       2 when some files were skipped

Common options:
  --out FILE                           write output to FILE instead of stdout

The defaults are those of the app.";

fn main() -> ExitCode {
    let args: Result<Vec<String>, _> = std::env::args_os().skip(1).map(|a| a.into_string()).collect();
    match args
        .map_err(|a| format!("not UTF-8: {}", a.to_string_lossy()))
        .and_then(|args| run(&args))
    {
        Ok(code) => code,
        Err(e) => {
            eprintln!("error: {e}");
            eprintln!("\n{USAGE}");
            ExitCode::FAILURE
        }
    }
}

/// Flag parser: `--key value` pairs, listed boolean flags, one positional.
pub(crate) struct Opts {
    pub(crate) file: String,
    pub(crate) flags: HashMap<String, String>,
    pub(crate) bools: Vec<String>,
}

impl Opts {
    pub(crate) fn has(&self, flag: &str) -> bool {
        self.bools.iter().any(|b| b == flag)
    }
}

pub(crate) fn parse_opts(args: &[String], allowed: &[&str], bool_flags: &[&str]) -> Result<Opts, String> {
    let mut flags = HashMap::new();
    let mut bools = Vec::new();
    let mut positional = Vec::new();
    let mut it = args.iter();
    while let Some(a) = it.next() {
        if let Some(key) = a.strip_prefix("--").filter(|k| bool_flags.contains(k)) {
            bools.push(key.to_string());
        } else if let Some(key) = a.strip_prefix("--") {
            if !allowed.contains(&key) {
                return Err(format!("unknown option --{key}"));
            }
            let v = it.next().ok_or(format!("--{key} needs a value"))?;
            flags.insert(key.to_string(), v.clone());
        } else {
            positional.push(a.clone());
        }
    }
    match positional.len() {
        0 => Err("missing input file".into()),
        1 => {
            let opts = Opts {
                file: positional.remove(0),
                flags,
                bools,
            };
            opts.protect(&opts.file)?;
            Ok(opts)
        }
        _ => Err(format!("unexpected argument '{}'", positional[1])),
    }
}

/// Whether two paths name one existing file.
fn same_file(a: &str, b: &str) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if let (Ok(a), Ok(b)) = (std::fs::metadata(a), std::fs::metadata(b)) {
            return a.dev() == b.dev() && a.ino() == b.ino();
        }
        false
    }
    #[cfg(not(unix))]
    matches!((std::fs::canonicalize(a), std::fs::canonicalize(b)), (Ok(a), Ok(b)) if a == b)
}

impl Opts {
    pub(crate) fn f64(&self, key: &str, default: f64) -> Result<f64, String> {
        match self.flags.get(key) {
            None => Ok(default),
            Some(v) => v
                .parse()
                .map_err(|_| format!("--{key}: '{v}' is not a number")),
        }
    }

    fn usize(&self, key: &str, default: usize) -> Result<usize, String> {
        match self.flags.get(key) {
            None => Ok(default),
            Some(v) => v
                .parse()
                .map_err(|_| format!("--{key}: '{v}' is not an integer")),
        }
    }

    fn f64_where(
        &self,
        key: &str,
        default: f64,
        ok: impl Fn(f64) -> bool,
        rule: &str,
    ) -> Result<f64, String> {
        let v = self.f64(key, default)?;
        if v.is_finite() && ok(v) {
            Ok(v)
        } else {
            Err(format!("--{key} must be {rule}"))
        }
    }

    /// A value inside the range the app's analysis settings accept.
    pub(crate) fn f64_in(&self, key: &str, default: f64, low: f64, high: f64) -> Result<f64, String> {
        self.f64_where(key, default, |v| (low..=high).contains(&v), &format!("between {low} and {high}"))
    }

    /// Number of formants, in the app's range.
    pub(crate) fn formant_count(&self, key: &str) -> Result<usize, String> {
        match self.usize(key, formant::FormantParams::default().max_formants)? {
            n @ 3..=6 => Ok(n),
            _ => Err(format!("--{key} must be between 3 and 6")),
        }
    }

    /// Formant ceiling, in the app's range.
    pub(crate) fn formant_ceiling(&self, key: &str) -> Result<f64, String> {
        self.f64_in(key, formant::FormantParams::default().ceiling_hz, 3000.0, 11000.0)
    }

    /// Lowest F0 the intensity window smooths over, in the app's range.
    pub(crate) fn min_pitch(&self) -> Result<f64, String> {
        self.f64_in("min-pitch", intensity::IntensityParams::default().min_pitch_hz, 30.0, 600.0)
    }

    /// An error if an output option names `input`.
    pub(crate) fn protect(&self, input: &str) -> Result<(), String> {
        for key in ["out", "write"] {
            if let Some(path) = self.flags.get(key).filter(|p| same_file(p, input)) {
                return Err(format!("--{key} {path} is an input file; choose another name"));
            }
        }
        Ok(())
    }

    pub(crate) fn emit(&self, content: &str) -> Result<(), String> {
        match self.flags.get("out") {
            None => write_stdout(content),
            Some(path) => std::fs::write(path, content).map_err(|e| format!("writing {path}: {e}")),
        }
    }
}

/// Pitch options, in the app's ranges, with the ceiling above the floor.
pub(crate) fn pitch_params(opts: &Opts) -> Result<pitch::F0Params, String> {
    let d = pitch::F0Params::default();
    let params = pitch::F0Params {
        time_step_s: opts.f64_in("step", d.time_step_s, 0.001, 0.1)?,
        f0_min_hz: opts.f64_in("floor", d.f0_min_hz, 30.0, 800.0)?,
        f0_max_hz: opts.f64_in("ceiling", d.f0_max_hz, 60.0, 2000.0)?,
        ..d
    };
    if params.f0_max_hz <= params.f0_min_hz {
        return Err("--ceiling must be greater than --floor".into());
    }
    Ok(params)
}

/// The bandwidth limit `--bandwidth-filter` asks for; without it, none.
pub(crate) fn bandwidth_limit(opts: &Opts) -> f64 {
    if opts.has("bandwidth-filter") {
        formant::MAX_BANDWIDTH_HZ
    } else {
        formant::FormantParams::default().max_bandwidth_hz
    }
}

/// A reader that stops early, as `head` does, ends the output normally.
fn write_stdout(content: &str) -> Result<(), String> {
    use std::io::Write as _;
    let mut out = std::io::stdout().lock();
    match out.write_all(content.as_bytes()).and_then(|()| out.flush()) {
        Err(e) if e.kind() == std::io::ErrorKind::BrokenPipe => Ok(()),
        r => r.map_err(|e| format!("writing output: {e}")),
    }
}

pub(crate) fn load_wav(path: &str) -> Result<wav::WavData, String> {
    // Core errors already name the file.
    wav::WavData::from_file(path).map_err(|e| e.to_string())
}

fn run(args: &[String]) -> Result<ExitCode, String> {
    let (cmd, rest) = args.split_first().ok_or("no command given")?;
    match cmd.as_str() {
        "info" => info(rest),
        "pitch" => pitch_cmd(rest),
        "voice" => voice_cmd(rest),
        "intensity" => intensity_cmd(rest),
        "formants" => formants_cmd(rest),
        "spectrogram" => spectrogram_cmd(rest),
        "textgrid" => textgrid_cmd(rest),
        "measure" => return measure::measure_cmd(rest),
        "--help" | "-h" | "help" => write_stdout(&format!("{USAGE}\n")),
        other => Err(format!("unknown command '{other}'")),
    }?;
    Ok(ExitCode::SUCCESS)
}

fn info(args: &[String]) -> Result<(), String> {
    let opts = parse_opts(args, &["out"], &[])?;
    let w = load_wav(&opts.file)?;
    let mut out = String::new();
    writeln!(
        out,
        "{}: {} Hz, {} ch, {} samples, {:.3} s",
        opts.file,
        w.sample_rate,
        w.channels,
        w.samples.len(),
        w.duration_s()
    )
    .unwrap();
    let peak = w.samples.iter().fold(0.0f64, |m, s| m.max(s.abs()));
    writeln!(out, "peak |sample| = {peak:.4}").unwrap();

    let f0 = pitch::track_f0(&w.samples, w.sample_rate, &Default::default());
    let mut voiced: Vec<f64> = f0.f0_hz.iter().copied().filter(|&f| f > 0.0).collect();
    writeln!(
        out,
        "F0: {} frames, {} voiced ({:.0}%)",
        f0.f0_hz.len(),
        voiced.len(),
        100.0 * voiced.len() as f64 / f0.f0_hz.len().max(1) as f64
    )
    .unwrap();
    if let Some(median) = measure::median(&mut voiced) {
        writeln!(out, "F0 median = {median:.1} Hz").unwrap();
    }
    let int = intensity::compute(&w.samples, w.sample_rate, &Default::default());
    let max_db = int.db.iter().fold(f64::NEG_INFINITY, |m, &d| m.max(d));
    writeln!(
        out,
        "intensity: {} frames, max {max_db:.1} dB",
        int.db.len()
    )
    .unwrap();
    opts.emit(&out)
}

fn pitch_cmd(args: &[String]) -> Result<(), String> {
    let opts = parse_opts(args, &["out", "step", "floor", "ceiling"], &[])?;
    let params = pitch_params(&opts)?;
    let w = load_wav(&opts.file)?;
    let t = pitch::track_f0(&w.samples, w.sample_rate, &params);
    let mut csv = String::from("time_s,f0_hz\n");
    for (time, f0) in t.times_s.iter().zip(&t.f0_hz) {
        writeln!(csv, "{time:.6},{f0:.3}").unwrap();
    }
    opts.emit(&csv)
}

fn voice_cmd(args: &[String]) -> Result<(), String> {
    let opts = parse_opts(
        args,
        &["out", "step", "floor", "ceiling"],
        &["ignore-pitch-edits"],
    )?;
    let params = pitch_params(&opts)?;
    opts.protect(&pitch_edits::sidecar_path(&opts.file))?;
    let w = load_wav(&opts.file)?;
    let mut f0 = pitch::track_f0(&w.samples, w.sample_rate, &params);
    let edited = measure::apply_sidecar_edits(
        &opts.file,
        &params,
        opts.has("ignore-pitch-edits"),
        &mut f0,
    )?;
    let r = voice_quality::analyze_with_track(&w.samples, w.sample_rate, &params, &f0);
    let na = |v: Option<f64>, p: usize| v.map_or("nan".into(), |x| format!("{x:.p$}"));
    let mut csv = String::from("metric,value\n");
    writeln!(csv, "mean_hnr_db,{}", na(r.mean_hnr_db, 3)).unwrap();
    writeln!(csv, "jitter_local,{}", na(r.jitter_local, 6)).unwrap();
    writeln!(csv, "shimmer_local,{}", na(r.shimmer_local, 6)).unwrap();
    writeln!(csv, "n_periods,{}", r.n_periods).unwrap();
    writeln!(csv, "median_f0_hz,{}", na(r.median_f0_hz, 3)).unwrap();
    writeln!(csv, "mean_f0_hz,{}", na(r.mean_f0_hz, 3)).unwrap();
    writeln!(csv, "sd_f0_hz,{}", na(r.sd_f0_hz, 3)).unwrap();
    if let Some(mask) = edited {
        let n = mask.iter().filter(|&&e| e).count();
        writeln!(csv, "f0_edited_frames,{n}").unwrap();
    }
    opts.emit(&csv)
}

fn intensity_cmd(args: &[String]) -> Result<(), String> {
    let opts = parse_opts(args, &["out", "step", "min-pitch"], &[])?;
    let d = intensity::IntensityParams::default();
    let params = intensity::IntensityParams {
        min_pitch_hz: opts.min_pitch()?,
        time_step_s: opts.f64_in("step", d.time_step_s, 0.001, 0.1)?,
    };
    let w = load_wav(&opts.file)?;
    let t = intensity::compute(&w.samples, w.sample_rate, &params);
    let mut csv = String::from("time_s,intensity_db\n");
    for (time, db) in t.times_s.iter().zip(&t.db) {
        writeln!(csv, "{time:.6},{db:.3}").unwrap();
    }
    opts.emit(&csv)
}

fn formants_cmd(args: &[String]) -> Result<(), String> {
    let opts = parse_opts(
        args,
        &["out", "step", "max", "ceiling", "window", "pre-emphasis"],
        &["raw", "bandwidth-filter", "praat-grid"],
    )?;
    if opts.has("raw") && opts.has("bandwidth-filter") {
        return Err("--raw cannot be combined with --bandwidth-filter".into());
    }
    let d = formant::FormantParams::default();
    let praat_grid = opts.has("praat-grid");
    let params = formant::FormantParams {
        time_step_s: if praat_grid && opts.f64("step", d.time_step_s)? == 0.0 {
            0.0
        } else {
            opts.f64_in("step", d.time_step_s, 0.001, 0.1)?
        },
        max_formants: opts.formant_count("max")?,
        ceiling_hz: opts.formant_ceiling("ceiling")?,
        window_s: opts.f64_where(
            "window",
            d.window_s,
            |v| v > 0.0 && v <= 1.0,
            "greater than 0 and at most 1",
        )?,
        pre_emphasis_hz: opts.f64_where("pre-emphasis", d.pre_emphasis_hz, |v| v >= 0.0, "at least 0")?,
        max_bandwidth_hz: bandwidth_limit(&opts),
        praat_grid,
    };
    let w = load_wav(&opts.file)?;
    let t = formant::track_formants(&w.samples, w.sample_rate, &params);
    let mut csv = String::from("time_s");
    for i in 1..=params.max_formants {
        write!(csv, ",f{i}_hz").unwrap();
    }
    csv.push('\n');
    for fr in &t.frames {
        write!(csv, "{:.6}", fr.time_s).unwrap();
        for i in 0..params.max_formants {
            let f = fr.formants_hz.get(i).copied().unwrap_or(0.0);
            write!(csv, ",{f:.3}").unwrap();
        }
        csv.push('\n');
    }
    opts.emit(&csv)
}

fn spectrogram_cmd(args: &[String]) -> Result<(), String> {
    let opts = parse_opts(
        args,
        &["out", "window", "step", "max-freq", "pre-emphasis"],
        &[],
    )?;
    let d = spectrogram::SpectrogramParams::default();
    let params = spectrogram::SpectrogramParams {
        window_s: opts.f64_in("window", d.window_s, 0.001, 0.1)?,
        time_step_s: opts.f64_in("step", d.time_step_s, 0.0005, 0.05)?,
        max_freq_hz: opts.f64_in("max-freq", d.max_freq_hz, 500.0, 22050.0)?,
        pre_emphasis_hz: opts.f64_in("pre-emphasis", d.pre_emphasis_hz, 0.0, 1000.0)?,
        window: d.window,
    };
    let w = load_wav(&opts.file)?;
    let sg = spectrogram::compute(&w.samples, w.sample_rate, &params);
    let mut csv = String::from("time_s");
    for bin in 0..sg.n_bins {
        write!(csv, ",{:.1}", bin as f64 * sg.freq_step_hz).unwrap();
    }
    csv.push('\n');
    for frame in 0..sg.n_frames {
        write!(
            csv,
            "{:.6}",
            sg.first_time_s + frame as f64 * sg.time_step_s
        )
        .unwrap();
        for bin in 0..sg.n_bins {
            write!(csv, ",{:.2}", sg.values_db[frame * sg.n_bins + bin]).unwrap();
        }
        csv.push('\n');
    }
    opts.emit(&csv)
}

fn textgrid_cmd(args: &[String]) -> Result<(), String> {
    let opts = parse_opts(args, &["out", "write"], &[])?;
    let tg = textgrid::parse_file(&opts.file)?;
    let mut out = String::new();
    writeln!(
        out,
        "{}: {:.6} .. {:.6} s, {} tier(s)",
        opts.file,
        tg.xmin,
        tg.xmax,
        tg.tiers.len()
    )
    .unwrap();
    for (i, tier) in tg.tiers.iter().enumerate() {
        match tier {
            textgrid::Tier::Interval(t) => {
                let non_empty = t.intervals.iter().filter(|iv| !iv.text.is_empty()).count();
                writeln!(
                    out,
                    "  {}: interval tier \"{}\": {} intervals ({} labelled)",
                    i + 1,
                    t.name,
                    t.intervals.len(),
                    non_empty
                )
                .unwrap();
            }
            textgrid::Tier::Point(t) => {
                writeln!(
                    out,
                    "  {}: point tier \"{}\": {} points",
                    i + 1,
                    t.name,
                    t.points.len()
                )
                .unwrap();
            }
        }
    }
    if let Some(dest) = opts.flags.get("write") {
        textgrid::write_file(dest, &tg)?;
        writeln!(out, "wrote long-form UTF-8 TextGrid to {dest}").unwrap();
    }
    opts.emit(&out)
}
