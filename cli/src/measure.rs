//! The `measure` subcommand: one row per interval or point of an annotation,
//! for one recording or a directory. cli/README.md describes the options.
//!
//! The default interval columns are those of the app's "Export measurements"
//! CSV. Missing measurements, and those at times outside the audio, are empty
//! cells; the track commands print 0.
//!
//! Edits in a sibling `<stem>.pitchedits.csv` are applied before measuring and
//! add a column with the number of edited frames. Edits made at other pitch
//! settings are an error, because the app would not apply them.

use openphon_core::{formant, intensity, pitch, pitch_edits, spectral, textgrid, wav};
use std::fmt::Write as _;
use std::process::ExitCode;

use crate::{Opts, load_wav, parse_opts};

/// CSV-escape a label: quote when it contains a comma, quote, or newline.
fn csv_escape(s: &str) -> String {
    if s.contains(',') || s.contains('"') || s.contains('\n') || s.contains('\r') {
        format!("\"{}\"", s.replace('"', "\"\""))
    } else {
        s.to_string()
    }
}

/// Index of the frame nearest `t`; `None` when the track is empty.
fn nearest_idx(times: &[f64], t: f64) -> Option<usize> {
    (0..times.len()).min_by(|&a, &b| (times[a] - t).abs().total_cmp(&(times[b] - t).abs()))
}

/// Whether time `t` lies in audio of this duration, to the microsecond that
/// TextGrid times are rounded to.
fn in_audio(t: f64, duration_s: f64) -> bool {
    (-1e-6..=duration_s + 1e-6).contains(&t)
}

/// Voiced F0 values on frames inside [t0, t1).
fn voiced_in(f0: &pitch::F0Track, t0: f64, t1: f64) -> Vec<f64> {
    f0.times_s
        .iter()
        .zip(&f0.f0_hz)
        .filter(|(t, f)| t.is_finite() && **t >= t0 && **t < t1 && f.is_finite() && **f > 0.0)
        .map(|(_, f)| *f)
        .collect()
}

/// Finite intensity values on frames inside [t0, t1); a frame of digital
/// silence has no level.
fn db_in(int: &intensity::IntensityTrack, t0: f64, t1: f64) -> Vec<f64> {
    int.times_s
        .iter()
        .zip(&int.db)
        .filter(|(t, v)| **t >= t0 && **t < t1 && v.is_finite() && **v > intensity::DB_FLOOR)
        .map(|(_, v)| *v)
        .collect()
}

fn mean(v: &[f64]) -> Option<f64> {
    if v.is_empty() {
        None
    } else {
        Some(v.iter().sum::<f64>() / v.len() as f64)
    }
}

pub(crate) fn median(v: &mut [f64]) -> Option<f64> {
    if v.is_empty() {
        None
    } else {
        v.sort_by(|a, b| a.total_cmp(b));
        let middle = v.len() / 2;
        Some(if v.len() % 2 == 0 {
            (v[middle - 1] + v[middle]) / 2.0
        } else {
            v[middle]
        })
    }
}

fn cell(value: Option<f64>) -> String {
    value
        .filter(|v| v.is_finite())
        .map_or(String::new(), |v| format!("{v:.3}"))
}

fn positive(value: f64) -> Option<f64> {
    (value.is_finite() && value > 0.0).then_some(value)
}

/// The interval of `tier` containing time `t`. Only the last interval includes
/// its end.
fn containing_interval(tier: &textgrid::IntervalTier, t: f64) -> Option<&textgrid::Interval> {
    tier.intervals
        .iter()
        .find(|iv| (t >= iv.xmin && t < iv.xmax) || (t == iv.xmax && iv.xmax >= tier.xmax))
}

/// Applies the sibling `<stem>.pitchedits.csv` to `f0` unless `ignore`,
/// returning the edited-frame mask; `None` when there is no such file.
pub(crate) fn apply_sidecar_edits(
    wav_path: &str,
    params: &pitch::F0Params,
    ignore: bool,
    f0: &mut pitch::F0Track,
) -> Result<Option<Vec<bool>>, String> {
    let edits_path = pitch_edits::sidecar_path(wav_path);
    if ignore || !std::path::Path::new(&edits_path).exists() {
        return Ok(None);
    }
    let edits = pitch_edits::PitchEdits::parse_file(&edits_path)?;
    if !edits.matches(params) {
        return Err(format!(
            "{edits_path} was made at time step {} s, floor {} Hz, ceiling {} Hz; \
             use those settings or pass --ignore-pitch-edits",
            edits.time_step_s, edits.f0_min_hz, edits.f0_max_hz
        ));
    }
    Ok(Some(edits.apply(f0)))
}

/// Analysis tracks computed once per file.
struct Tracks {
    f0: pitch::F0Track,
    /// Per-frame mask of manually corrected F0 frames, when edits applied.
    f0_edited: Option<Vec<bool>>,
    int: intensity::IntensityTrack,
    fmn: formant::FormantTrack,
}

struct MeasureConfig {
    tier: Option<String>,
    all: bool,
    mid50: bool,
    contour: bool,
    moments: bool,
    join: Option<String>,
    rel_tier: Option<String>,
    pitch_params: pitch::F0Params,
    intensity_params: intensity::IntensityParams,
    formant_params: formant::FormantParams,
    ignore_pitch_edits: bool,
}

/// One file's rows, before the optional edited-frames column is appended.
struct Measured {
    is_point: bool,
    rows: Vec<String>,
    /// Edited-frame count per row; `None` when no edits applied.
    edited: Option<Vec<usize>>,
}

impl Measured {
    /// Rows with the edited-frames column when `with_column`; files without
    /// edits then contribute 0.
    fn finish(self, with_column: bool) -> Vec<String> {
        if !with_column {
            return self.rows;
        }
        let counts = self.edited.unwrap_or_else(|| vec![0; self.rows.len()]);
        self.rows
            .into_iter()
            .zip(counts)
            .map(|(r, c)| format!("{r},{c}"))
            .collect()
    }
}
impl MeasureConfig {
    fn from_opts(opts: &Opts) -> Result<MeasureConfig, String> {
        let pitch_params = crate::pitch_params(opts)?;
        let time_step_s = pitch_params.time_step_s;
        Ok(MeasureConfig {
            tier: opts.flags.get("tier").cloned(),
            all: opts.has("all"),
            mid50: opts.has("mid50"),
            contour: opts.has("contour"),
            moments: opts.has("moments"),
            join: opts.flags.get("join").cloned(),
            rel_tier: opts.flags.get("rel-tier").cloned(),
            pitch_params,
            intensity_params: intensity::IntensityParams {
                time_step_s,
                min_pitch_hz: opts.min_pitch()?,
            },
            formant_params: formant::FormantParams {
                time_step_s,
                max_formants: opts.formant_count("max-formants")?,
                ceiling_hz: opts.formant_ceiling("formant-ceiling")?,
                max_bandwidth_hz: crate::bandwidth_limit(opts),
                ..Default::default()
            },
            ignore_pitch_edits: opts.has("ignore-pitch-edits"),
        })
    }

    fn header(&self, is_point: bool, edited: bool) -> String {
        let mut h = if is_point {
            self.point_header()
        } else {
            self.interval_header()
        };
        if edited {
            h.push_str(if is_point {
                ",f0_edited"
            } else {
                ",f0_edited_frames"
            });
        }
        h
    }

    fn interval_header(&self) -> String {
        let mut h = String::from(
            "tier,label,tmin_s,tmax_s,duration_s,mean_f0_hz,median_f0_hz,\
             f1_mid_hz,f2_mid_hz,f3_mid_hz,mean_intensity_db,\
             f0_frames,voiced_f0_frames,intensity_frames",
        );
        if self.contour {
            h.push_str(",f0_20_hz,f0_50_hz,f0_80_hz,int_20_db,int_50_db,int_80_db");
        }
        if self.moments {
            h.push_str(",cog_hz,spec_sd_hz,skewness,kurtosis");
        }
        if self.join.is_some() {
            h.push_str(",join_label");
        }
        h
    }

    fn point_header(&self) -> String {
        let mut h = String::from("tier,label,time_s,f0_hz,intensity_db,f1_hz,f2_hz,f3_hz");
        if self.rel_tier.is_some() {
            h.push_str(",rel_label,to_start_s,to_end_s");
        }
        h
    }
}

fn sibling_textgrid(wav_path: &str) -> Option<String> {
    let n = wav_path.len().saturating_sub(4);
    let base = match wav_path.get(n..) {
        Some(ext) if ext.eq_ignore_ascii_case(".wav") => &wav_path[..n],
        _ => wav_path,
    };
    for ext in ["TextGrid", "textgrid"] {
        let p = format!("{base}.{ext}");
        if std::path::Path::new(&p).exists() {
            return Some(p);
        }
    }
    None
}

fn find_interval_tier<'a>(
    tg: &'a textgrid::TextGrid,
    name: &str,
    role: &str,
) -> Result<&'a textgrid::IntervalTier, String> {
    tg.tiers
        .iter()
        .find_map(|t| match t {
            textgrid::Tier::Interval(it) if it.name == name => Some(it),
            _ => None,
        })
        .ok_or(format!("no interval tier named \"{name}\" ({role})"))
}

/// Measurement rows (no header) for one WAV + TextGrid pair.
fn measure_file(wav_path: &str, grid_path: &str, cfg: &MeasureConfig) -> Result<Measured, String> {
    let tg = textgrid::parse_file(grid_path)?;

    enum Chosen<'a> {
        Interval(&'a textgrid::IntervalTier),
        Point(&'a textgrid::PointTier),
    }
    let chosen = match &cfg.tier {
        Some(name) => tg
            .tiers
            .iter()
            .find_map(|t| match t {
                textgrid::Tier::Interval(it) if &it.name == name => Some(Chosen::Interval(it)),
                textgrid::Tier::Point(pt) if &pt.name == name => Some(Chosen::Point(pt)),
                _ => None,
            })
            .ok_or(format!("no tier named \"{name}\" in {grid_path}"))?,
        None => tg
            .tiers
            .iter()
            .find_map(|t| match t {
                textgrid::Tier::Interval(it) => Some(Chosen::Interval(it)),
                _ => None,
            })
            .ok_or(format!("{grid_path} has no interval tier"))?,
    };

    let join_tier = match &cfg.join {
        Some(name) => Some(find_interval_tier(&tg, name, "--join")?),
        None => None,
    };
    let rel_tier = match &cfg.rel_tier {
        Some(name) => Some(find_interval_tier(&tg, name, "--rel-tier")?),
        None => None,
    };

    let w = load_wav(wav_path)?;
    let mut f0 = pitch::track_f0(&w.samples, w.sample_rate, &cfg.pitch_params);
    let f0_edited =
        apply_sidecar_edits(wav_path, &cfg.pitch_params, cfg.ignore_pitch_edits, &mut f0)?;
    let tracks = Tracks {
        f0,
        f0_edited,
        int: intensity::compute(&w.samples, w.sample_rate, &cfg.intensity_params),
        fmn: formant::track_formants(&w.samples, w.sample_rate, &cfg.formant_params),
    };

    let (is_point, rows, edited) = match chosen {
        Chosen::Interval(it) => {
            let (rows, edited) = interval_rows(it, &w, &tracks, cfg, join_tier);
            (false, rows, edited)
        }
        Chosen::Point(pt) => {
            let (rows, edited) = point_rows(pt, w.duration_s(), &tracks, cfg, rel_tier);
            (true, rows, edited)
        }
    };
    Ok(Measured {
        is_point,
        rows,
        edited: tracks.f0_edited.as_ref().map(|_| edited),
    })
}

/// Manually corrected frames inside [t0, t1).
fn edited_in(tracks: &Tracks, t0: f64, t1: f64) -> usize {
    let Some(mask) = &tracks.f0_edited else {
        return 0;
    };
    tracks
        .f0
        .times_s
        .iter()
        .zip(mask)
        .filter(|(t, e)| **e && **t >= t0 && **t < t1)
        .count()
}

fn interval_rows(
    tier: &textgrid::IntervalTier,
    wav: &wav::WavData,
    tracks: &Tracks,
    cfg: &MeasureConfig,
    join_tier: Option<&textgrid::IntervalTier>,
) -> (Vec<String>, Vec<usize>) {
    let mut rows = Vec::new();
    let mut edited = Vec::new();
    for iv in &tier.intervals {
        if iv.text.is_empty() && !cfg.all {
            continue;
        }
        let dur = iv.xmax - iv.xmin;
        let (a0, a1) = if cfg.mid50 {
            (iv.xmin + 0.25 * dur, iv.xmin + 0.75 * dur)
        } else {
            (iv.xmin, iv.xmax)
        };
        edited.push(edited_in(tracks, a0, a1));
        let mut voiced = voiced_in(&tracks.f0, a0, a1);
        let f0_frames = tracks
            .f0
            .times_s
            .iter()
            .zip(&tracks.f0.f0_hz)
            .filter(|(t, f)| t.is_finite() && **t >= a0 && **t < a1 && f.is_finite())
            .count();
        let mean_f0 = mean(&voiced);
        let median_f0 = median(&mut voiced);
        let db = db_in(&tracks.int, a0, a1);
        let mean_db = mean(&db);

        let mid = 0.5 * (iv.xmin + iv.xmax);
        let mut f_mid = [None; 3];
        if let Some(frame) = tracks
            .fmn
            .frames
            .iter()
            .filter(|f| f.time_s.is_finite() && f.time_s >= iv.xmin && f.time_s < iv.xmax)
            .filter(|_| in_audio(mid, wav.duration_s()))
            .min_by(|a, b| (a.time_s - mid).abs().total_cmp(&(b.time_s - mid).abs()))
        {
            for (slot, val) in f_mid.iter_mut().zip(&frame.formants_hz) {
                *slot = positive(*val);
            }
        }

        let mut row = format!(
            "{},{},{:.6},{:.6},{:.6},{},{},{},{},{},{},{},{},{}",
            csv_escape(&tier.name),
            csv_escape(&iv.text),
            iv.xmin,
            iv.xmax,
            dur,
            cell(mean_f0),
            cell(median_f0),
            cell(f_mid[0]),
            cell(f_mid[1]),
            cell(f_mid[2]),
            cell(mean_db),
            f0_frames,
            voiced.len(),
            db.len()
        );
        if cfg.contour {
            for frac in [0.2, 0.5, 0.8] {
                let t = iv.xmin + frac * dur;
                let f = nearest_idx(&tracks.f0.times_s, t)
                    .filter(|&i| tracks.f0.times_s[i] >= iv.xmin && tracks.f0.times_s[i] < iv.xmax)
                    .filter(|_| in_audio(t, wav.duration_s()))
                    .and_then(|i| positive(tracks.f0.f0_hz[i]));
                write!(row, ",{}", cell(f)).unwrap();
            }
            for frac in [0.2, 0.5, 0.8] {
                let t = iv.xmin + frac * dur;
                let v = nearest_idx(&tracks.int.times_s, t)
                    .filter(|&i| {
                        tracks.int.times_s[i] >= iv.xmin && tracks.int.times_s[i] < iv.xmax
                    })
                    .filter(|_| in_audio(t, wav.duration_s()))
                    .map(|i| tracks.int.db[i]);
                write!(row, ",{}", cell(v)).unwrap();
            }
        }
        if cfg.moments {
            // The middle 50%: boundary transitions dominate a whole interval.
            let sr = wav.sample_rate as f64;
            let i0 = ((iv.xmin + 0.25 * dur) * sr).round().max(0.0) as usize;
            let i1 = (((iv.xmin + 0.75 * dur) * sr).round() as usize).min(wav.samples.len());
            let m = if i1 > i0 {
                spectral::moments(&wav.samples[i0..i1], wav.sample_rate)
            } else {
                None
            };
            match m {
                Some(m) => write!(
                    row,
                    ",{:.3},{:.3},{:.4},{:.4}",
                    m.cog_hz, m.sd_hz, m.skewness, m.kurtosis
                )
                .unwrap(),
                None => row.push_str(",,,,"),
            }
        }
        if let Some(jt) = join_tier {
            let label = containing_interval(jt, mid).map_or("", |j| j.text.as_str());
            write!(row, ",{}", csv_escape(label)).unwrap();
        }
        rows.push(row);
    }
    (rows, edited)
}

fn point_rows(
    tier: &textgrid::PointTier,
    duration_s: f64,
    tracks: &Tracks,
    cfg: &MeasureConfig,
    rel_tier: Option<&textgrid::IntervalTier>,
) -> (Vec<String>, Vec<usize>) {
    let mut rows = Vec::new();
    let mut edited = Vec::new();
    for point in &tier.points {
        if point.mark.is_empty() && !cfg.all {
            continue;
        }
        let inside = in_audio(point.time, duration_s);
        let fi = nearest_idx(&tracks.f0.times_s, point.time).filter(|_| inside);
        let f = fi.and_then(|i| positive(tracks.f0.f0_hz[i]));
        edited.push(match (&tracks.f0_edited, fi) {
            (Some(mask), Some(i)) => usize::from(mask[i]),
            _ => 0,
        });
        let db = nearest_idx(&tracks.int.times_s, point.time)
            .filter(|_| inside)
            .map(|i| tracks.int.db[i]);
        let mut fs = [None; 3];
        let nearest = tracks.fmn.frames.iter().min_by(|a, b| {
            (a.time_s - point.time)
                .abs()
                .total_cmp(&(b.time_s - point.time).abs())
        });
        if let Some(frame) = nearest.filter(|_| inside) {
            for (slot, val) in fs.iter_mut().zip(&frame.formants_hz) {
                *slot = positive(*val);
            }
        }
        let mut row = format!(
            "{},{},{:.6},{},{},{},{},{}",
            csv_escape(&tier.name),
            csv_escape(&point.mark),
            point.time,
            cell(f),
            cell(db),
            cell(fs[0]),
            cell(fs[1]),
            cell(fs[2])
        );
        if let Some(rt) = rel_tier {
            match containing_interval(rt, point.time) {
                Some(iv) => write!(
                    row,
                    ",{},{:.6},{:.6}",
                    csv_escape(&iv.text),
                    point.time - iv.xmin,
                    iv.xmax - point.time
                )
                .unwrap(),
                // Distances stay empty: 0.0 would read as a distance.
                None => row.push_str(",,,"),
            }
        }
        rows.push(row);
    }
    (rows, edited)
}

pub fn measure_cmd(args: &[String]) -> Result<ExitCode, String> {
    let opts = parse_opts(
        args,
        &[
            "out",
            "textgrid",
            "tier",
            "step",
            "floor",
            "ceiling",
            "formant-ceiling",
            "max-formants",
            "min-pitch",
            "join",
            "rel-tier",
        ],
        &[
            "all", "mid50", "contour", "moments", "ignore-pitch-edits", "bandwidth-filter",
        ],
    )?;
    let cfg = MeasureConfig::from_opts(&opts)?;

    if std::path::Path::new(&opts.file).is_dir() {
        return batch(&opts, &cfg);
    }

    let grid_path = match opts.flags.get("textgrid") {
        Some(p) => p.clone(),
        None => sibling_textgrid(&opts.file).ok_or(format!(
            "no sibling TextGrid for {}; pass --textgrid FILE",
            opts.file
        ))?,
    };
    opts.protect(&grid_path)?;
    opts.protect(&pitch_edits::sidecar_path(&opts.file))?;
    let m = measure_file(&opts.file, &grid_path, &cfg)?;
    let with_column = m.edited.is_some();
    let mut csv = cfg.header(m.is_point, with_column);
    csv.push('\n');
    for r in m.finish(with_column) {
        csv.push_str(&r);
        csv.push('\n');
    }
    opts.emit(&csv)?;
    Ok(ExitCode::SUCCESS)
}

/// Measures every *.wav in the directory that has a sibling TextGrid, with a
/// leading `file` column. Files that fail are reported and skipped, and the
/// exit status is then 2.
fn batch(opts: &Opts, cfg: &MeasureConfig) -> Result<ExitCode, String> {
    if opts.flags.contains_key("textgrid") {
        return Err("--textgrid cannot be combined with a directory input".into());
    }
    let mut wavs: Vec<std::path::PathBuf> = std::fs::read_dir(&opts.file)
        .map_err(|e| format!("{}: {e}", opts.file))?
        .filter_map(|e| e.ok())
        .map(|e| e.path())
        .filter(|p| {
            p.extension()
                .and_then(|x| x.to_str())
                .is_some_and(|x| x.eq_ignore_ascii_case("wav"))
        })
        .collect();
    wavs.sort();
    for wav in &wavs {
        let wav = wav.to_string_lossy();
        opts.protect(&wav)?;
        opts.protect(&pitch_edits::sidecar_path(&wav))?;
        if let Some(grid) = sibling_textgrid(&wav) {
            opts.protect(&grid)?;
        }
    }

    let mut kind: Option<bool> = None;
    let mut results: Vec<(String, Measured)> = Vec::new();
    let mut skipped: Vec<String> = Vec::new();
    for wav_path in &wavs {
        let wav_str = wav_path.to_string_lossy().to_string();
        let Some(grid_path) = sibling_textgrid(&wav_str) else {
            continue; // un-annotated audio is expected in a corpus dir
        };
        let name = wav_path
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or(wav_str.clone());
        match measure_file(&wav_str, &grid_path, cfg) {
            Ok(m) => {
                match kind {
                    None => kind = Some(m.is_point),
                    Some(prev) if prev != m.is_point => {
                        eprintln!(
                            "skipping {name}: its tier kind produces different \
                             columns than earlier files"
                        );
                        skipped.push(name);
                        continue;
                    }
                    Some(_) => {}
                }
                results.push((name, m));
            }
            Err(e) => {
                eprintln!("skipping {name}: {e}");
                skipped.push(name);
            }
        }
    }
    let is_point = kind.ok_or_else(|| {
        if skipped.is_empty() {
            "no WAV with a sibling TextGrid found in the directory".to_string()
        } else {
            format!(
                "none of the {} annotated file(s) could be measured: {}",
                skipped.len(),
                skipped.join(", ")
            )
        }
    })?;
    let with_column = results.iter().any(|(_, m)| m.edited.is_some());
    let mut csv = format!("file,{}\n", cfg.header(is_point, with_column));
    let measured = results.len();
    for (name, m) in results {
        for r in m.finish(with_column) {
            csv.push_str(&format!("{},{r}\n", csv_escape(&name)));
        }
    }
    eprintln!("measured {measured} file(s)");
    opts.emit(&csv)?;
    if skipped.is_empty() {
        return Ok(ExitCode::SUCCESS);
    }
    eprintln!("skipped {} file(s): {}", skipped.len(), skipped.join(", "));
    Ok(ExitCode::from(2))
}

#[cfg(test)]
mod tests {
    use super::*;
    use openphon_core::textgrid::{Interval, IntervalTier};

    fn tier() -> IntervalTier {
        IntervalTier {
            name: "words".into(),
            xmin: 0.0,
            xmax: 1.0,
            intervals: vec![
                Interval {
                    xmin: 0.0,
                    xmax: 0.4,
                    text: "casa".into(),
                },
                Interval {
                    xmin: 0.4,
                    xmax: 1.0,
                    text: "sol".into(),
                },
            ],
        }
    }

    #[test]
    fn containing_interval_uses_half_open_intervals() {
        let t = tier();
        assert_eq!(containing_interval(&t, 0.0).unwrap().text, "casa");
        assert_eq!(containing_interval(&t, 0.4).unwrap().text, "sol");
        // The tier's end time belongs to the last interval.
        assert_eq!(containing_interval(&t, 1.0).unwrap().text, "sol");
        assert!(containing_interval(&t, 1.5).is_none());
    }

    #[test]
    fn mean_and_median_distinguish_missing_and_even_samples() {
        assert_eq!(mean(&[]), None);
        assert_eq!(median(&mut []), None);
        assert_eq!(mean(&[2.0, 4.0]), Some(3.0));
        assert_eq!(median(&mut [5.0, 1.0, 3.0]), Some(3.0));
        assert_eq!(median(&mut [201.0, 200.0, 201.0, 200.0]), Some(200.5));
    }

    #[test]
    fn nearest_idx_picks_closest_frame() {
        let times = [0.0, 0.1, 0.2];
        assert_eq!(nearest_idx(&times, 0.14), Some(1));
        assert_eq!(nearest_idx(&times, 0.19), Some(2));
        assert_eq!(nearest_idx(&[], 0.1), None);
    }

    #[test]
    fn headers_grow_only_with_flags() {
        let base = MeasureConfig {
            tier: None,
            all: false,
            mid50: false,
            contour: false,
            moments: false,
            join: None,
            rel_tier: None,
            pitch_params: Default::default(),
            intensity_params: Default::default(),
            formant_params: Default::default(),
            ignore_pitch_edits: false,
        };
        assert_eq!(
            base.interval_header(),
            "tier,label,tmin_s,tmax_s,duration_s,mean_f0_hz,median_f0_hz,\
             f1_mid_hz,f2_mid_hz,f3_mid_hz,mean_intensity_db,\
             f0_frames,voiced_f0_frames,intensity_frames"
        );
        assert_eq!(base.header(false, false), base.interval_header());
        assert!(
            base.header(false, true)
                .ends_with(",intensity_frames,f0_edited_frames")
        );
        assert!(base.header(true, true).ends_with(",f3_hz,f0_edited"));
        let full = MeasureConfig {
            contour: true,
            moments: true,
            join: Some("words".into()),
            rel_tier: Some("words".into()),
            ..base
        };
        assert!(full.interval_header().ends_with(
            ",f0_20_hz,f0_50_hz,f0_80_hz,int_20_db,int_50_db,int_80_db,\
             cog_hz,spec_sd_hz,skewness,kurtosis,join_label"
        ));
        assert!(
            full.point_header()
                .ends_with(",rel_label,to_start_s,to_end_s")
        );
    }

    #[test]
    fn sidecar_edits_apply_only_at_their_settings() {
        let dir = std::env::temp_dir().join(format!("openphon-edits-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let wav = dir.join("take.wav").to_string_lossy().into_owned();
        let params = pitch::F0Params::default();
        let track = || pitch::F0Track {
            times_s: vec![0.01, 0.02, 0.03],
            f0_hz: vec![200.0, 400.0, 200.0],
        };
        let mut f0 = track();
        assert_eq!(apply_sidecar_edits(&wav, &params, false, &mut f0), Ok(None));
        std::fs::write(
            pitch_edits::sidecar_path(&wav),
            "# openphon pitch edits 1; time_step_s=0.01; f0_min_hz=75; f0_max_hz=600\n\
             time_s,f0_hz\n0.020000,200.000\n",
        )
        .unwrap();
        let mask = apply_sidecar_edits(&wav, &params, false, &mut f0).unwrap();
        assert_eq!(mask, Some(vec![false, true, false]));
        assert_eq!(f0.f0_hz, vec![200.0, 200.0, 200.0]);
        let mut f0 = track();
        assert_eq!(apply_sidecar_edits(&wav, &params, true, &mut f0), Ok(None));
        assert_eq!(f0.f0_hz[1], 400.0);
        let other = pitch::F0Params {
            f0_max_hz: 500.0,
            ..params
        };
        let err = apply_sidecar_edits(&wav, &other, false, &mut f0).unwrap_err();
        assert!(err.contains("--ignore-pitch-edits"), "{err}");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn rows_gain_the_edited_column_only_when_asked() {
        let m = || Measured {
            is_point: false,
            rows: vec!["a".into(), "b".into()],
            edited: None,
        };
        assert_eq!(m().finish(false), vec!["a", "b"]);
        assert_eq!(m().finish(true), vec!["a,0", "b,0"]);
        let e = Measured {
            edited: Some(vec![3, 0]),
            ..m()
        };
        assert_eq!(e.finish(true), vec!["a,3", "b,0"]);
    }

    fn config() -> MeasureConfig {
        MeasureConfig {
            tier: None,
            all: false,
            mid50: false,
            contour: false,
            moments: false,
            join: None,
            rel_tier: None,
            pitch_params: Default::default(),
            intensity_params: Default::default(),
            formant_params: Default::default(),
            ignore_pitch_edits: false,
        }
    }

    #[test]
    fn interval_missingness_and_finite_counts_match_app_recipe() {
        let times = vec![0.0, 0.1, 0.2, 0.3, 0.4, 0.5];
        let tracks = Tracks {
            f0: pitch::F0Track {
                times_s: times.clone(),
                f0_hz: vec![100.0, f64::NAN, 0.0, 200.0, f64::INFINITY, 400.0],
            },
            f0_edited: None,
            int: intensity::IntensityTrack {
                times_s: times,
                db: vec![0.0, f64::NAN, f64::INFINITY, f64::NEG_INFINITY, 0.0, 50.0],
            },
            fmn: formant::FormantTrack {
                frames: vec![formant::FormantFrame {
                    time_s: 0.25,
                    formants_hz: vec![500.0, 0.0, f64::NAN],
                    bandwidths_hz: vec![80.0; 3],
                }],
            },
        };
        let tier = IntervalTier {
            name: "phones".into(),
            xmin: 0.0,
            xmax: 0.5,
            intervals: vec![Interval {
                xmin: 0.0,
                xmax: 0.5,
                text: "a".into(),
            }],
        };
        let wav = wav::WavData {
            sample_rate: 100,
            channels: 1,
            samples: vec![0.0; 50],
        };
        let (rows, _) = interval_rows(&tier, &wav, &tracks, &config(), None);
        assert_eq!(
            rows,
            vec!["phones,a,0.000000,0.500000,0.500000,150.000,150.000,500.000,,,0.000,3,2,2"]
        );

        let outside_tier = IntervalTier {
            name: "phones".into(),
            xmin: 1.0,
            xmax: 2.0,
            intervals: vec![Interval {
                xmin: 1.0,
                xmax: 2.0,
                text: "outside".into(),
            }],
        };
        let (rows, _) = interval_rows(&outside_tier, &wav, &tracks, &config(), None);
        assert_eq!(
            rows,
            vec!["phones,outside,1.000000,2.000000,1.000000,,,,,,,0,0,0"]
        );
    }

    #[test]
    fn missing_values_are_blank_and_zero_db_is_kept() {
        let tracks = Tracks {
            f0: pitch::F0Track {
                times_s: vec![0.2],
                f0_hz: vec![0.0],
            },
            f0_edited: None,
            int: intensity::IntensityTrack {
                times_s: vec![0.2],
                db: vec![0.0],
            },
            fmn: formant::FormantTrack { frames: vec![] },
        };
        let points = textgrid::PointTier {
            name: "points".into(),
            xmin: 0.0,
            xmax: 1.0,
            points: vec![textgrid::Point {
                time: 0.2,
                mark: "a".into(),
            }],
        };
        let (rows, _) = point_rows(&points, 1.0, &tracks, &config(), None);
        assert_eq!(rows, vec!["points,a,0.200000,,0.000,,,"]);
        let cfg = MeasureConfig {
            contour: true,
            moments: true,
            ..config()
        };
        let wav = wav::WavData {
            sample_rate: 100,
            channels: 1,
            samples: vec![0.0; 100],
        };
        let (rows, _) = interval_rows(&tier(), &wav, &tracks, &cfg, None);
        assert!(
            rows[0].ends_with(",1,0,1,,,,0.000,0.000,0.000,,,,"),
            "{}",
            rows[0]
        );
        assert!(rows[1].ends_with(",0,0,0,,,,,,,,,,"), "{}", rows[1]);
    }

    #[test]
    fn csv_escapes_carriage_returns_and_preserves_multiline_fields() {
        assert_eq!(csv_escape("tier\rname"), "\"tier\rname\"");
        assert_eq!(
            csv_escape("first\n\nsecond, \"quoted\"\rline"),
            "\"first\n\nsecond, \"\"quoted\"\"\rline\""
        );
    }

    fn tracks(times: Vec<f64>, f0_hz: Vec<f64>, db: Vec<f64>) -> Tracks {
        Tracks {
            f0: pitch::F0Track {
                times_s: times.clone(),
                f0_hz,
            },
            f0_edited: None,
            int: intensity::IntensityTrack { times_s: times, db },
            fmn: formant::FormantTrack { frames: vec![] },
        }
    }

    fn interval_tier(name: &str, xmax: f64, intervals: &[(f64, f64, &str)]) -> IntervalTier {
        IntervalTier {
            name: name.into(),
            xmin: 0.0,
            xmax,
            intervals: intervals
                .iter()
                .map(|&(xmin, xmax, text)| Interval {
                    xmin,
                    xmax,
                    text: text.into(),
                })
                .collect(),
        }
    }

    fn silent(sample_rate: u32, n: usize) -> wav::WavData {
        wav::WavData {
            sample_rate,
            channels: 1,
            samples: vec![0.0; n],
        }
    }

    fn temp_dir(tag: &str) -> std::path::PathBuf {
        let dir =
            std::env::temp_dir().join(format!("openphon-measure-{tag}-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn csv_escape_quotes_only_labels_that_need_it() {
        assert_eq!(csv_escape("casa"), "casa");
        assert_eq!(csv_escape("ñandú ˈa"), "ñandú ˈa");
        assert_eq!(csv_escape("a,b"), "\"a,b\"");
        assert_eq!(csv_escape("say \"hi\""), "\"say \"\"hi\"\"\"");
        assert_eq!(csv_escape(""), "");
    }

    #[test]
    fn cells_blank_missing_and_non_finite_values() {
        assert_eq!(cell(None), "");
        assert_eq!(cell(Some(f64::NAN)), "");
        assert_eq!(cell(Some(f64::INFINITY)), "");
        assert_eq!(cell(Some(-300.0)), "-300.000");
        assert_eq!(cell(Some(0.0)), "0.000");
        assert_eq!(cell(Some(1.23456)), "1.235");
        assert_eq!(positive(0.0), None);
        assert_eq!(positive(-5.0), None);
        assert_eq!(positive(f64::NAN), None);
        assert_eq!(positive(f64::INFINITY), None);
        assert_eq!(positive(212.5), Some(212.5));
    }

    #[test]
    fn frame_selection_is_half_open() {
        let t = tracks(
            vec![0.1, 0.2, f64::NAN, 0.3],
            vec![100.0, 0.0, 150.0, 200.0],
            vec![60.0, f64::NEG_INFINITY, 70.0, 80.0],
        );
        // 0.2 s is unvoiced, NaN is no time, and 0.3 s is the excluded end.
        assert_eq!(voiced_in(&t.f0, 0.1, 0.3), vec![100.0]);
        assert_eq!(voiced_in(&t.f0, 0.1, 0.30001), vec![100.0, 200.0]);
        // NaN times fail both comparisons.
        assert_eq!(db_in(&t.int, 0.1, 0.3), vec![60.0]);
        assert_eq!(db_in(&t.int, 0.0, 1.0), vec![60.0, 80.0]);
    }

    #[test]
    fn digital_silence_is_left_out_of_the_mean_intensity() {
        // A silent frame has no level. app/test/measurements_test.dart has the
        // same values.
        let mut db = vec![60.0; 10];
        db[3] = intensity::DB_FLOOR;
        let times: Vec<f64> = (0..10).map(|i| i as f64 / 10.0).collect();
        let t = tracks(times, vec![0.0; 10], db);
        let tier = interval_tier("v", 1.0, &[(0.0, 1.0, "v"), (0.25, 0.35, "s")]);
        let (rows, _) = interval_rows(&tier, &silent(100, 100), &t, &config(), None);
        assert!(rows[0].ends_with(",60.000,10,0,9"), "{}", rows[0]);
        assert!(rows[1].ends_with(",,1,0,0"), "{}", rows[1]);
    }

    #[test]
    fn edited_frames_are_counted_inside_the_window_only() {
        let mut t = tracks(vec![0.0, 0.1, 0.2, 0.3], vec![100.0; 4], vec![60.0; 4]);
        assert_eq!(edited_in(&t, 0.0, 1.0), 0);
        t.f0_edited = Some(vec![true, false, true, true]);
        assert_eq!(edited_in(&t, 0.0, 1.0), 3);
        assert_eq!(edited_in(&t, 0.1, 0.3), 1);
        assert_eq!(edited_in(&t, 0.3, 0.3), 0);
    }

    #[test]
    fn unlabelled_intervals_are_skipped_unless_all() {
        let t = tracks(vec![0.05], vec![100.0], vec![60.0]);
        let tier = interval_tier("p", 1.0, &[(0.0, 0.5, ""), (0.5, 1.0, "a")]);
        let wav = silent(100, 100);
        let (rows, edited) = interval_rows(&tier, &wav, &t, &config(), None);
        assert_eq!(rows.len(), 1);
        assert!(rows[0].starts_with("p,a,0.500000,1.000000,0.500000,"));
        assert_eq!(edited, vec![0]);
        let all = MeasureConfig {
            all: true,
            ..config()
        };
        let (rows, _) = interval_rows(&tier, &wav, &t, &all, None);
        assert_eq!(rows.len(), 2);
        assert!(rows[0].starts_with("p,,0.000000,0.500000,0.500000,100.000,"));
    }

    #[test]
    fn mid50_leaves_the_formant_midpoint_alone() {
        let times: Vec<f64> = (0..10).map(|i| i as f64 / 10.0).collect();
        let mut t = tracks(
            times,
            (0..10).map(|i| 100.0 + 10.0 * i as f64).collect(),
            (0..10).map(|i| 50.0 + i as f64).collect(),
        );
        t.f0_edited = Some((0..10).map(|i| i == 1 || i == 5).collect());
        t.fmn.frames.push(formant::FormantFrame {
            time_s: 0.5,
            formants_hz: vec![500.0, 1500.0, 2500.0],
            bandwidths_hz: vec![80.0; 3],
        });
        let tier = interval_tier("v", 1.0, &[(0.0, 1.0, "v")]);
        let wav = silent(100, 100);
        let (rows, edited) = interval_rows(&tier, &wav, &t, &config(), None);
        // All ten frames: F0 100..190, dB 50..59.
        assert_eq!(
            rows,
            vec![
                "v,v,0.000000,1.000000,1.000000,145.000,145.000,500.000,1500.000,2500.000,54.500,10,10,10"
            ]
        );
        assert_eq!(edited, vec![2]);
        let mid50 = MeasureConfig {
            mid50: true,
            ..config()
        };
        let (rows, edited) = interval_rows(&tier, &wav, &t, &mid50, None);
        // [0.25, 0.75) holds the frames at 0.3..0.7 s.
        assert_eq!(
            rows,
            vec![
                "v,v,0.000000,1.000000,1.000000,150.000,150.000,500.000,1500.000,2500.000,55.000,5,5,5"
            ]
        );
        assert_eq!(edited, vec![1]);
    }

    #[test]
    fn contour_ignores_nearest_frames_outside_the_interval() {
        let t = tracks(vec![0.0, 0.9], vec![200.0, 220.0], vec![60.0, 62.0]);
        let cfg = MeasureConfig {
            contour: true,
            ..config()
        };
        let wav = silent(100, 100);
        // The frames nearest to 0.44, 0.5 and 0.56 s lie outside [0.4, 0.6).
        let inside = interval_tier("v", 1.0, &[(0.4, 0.6, "v")]);
        let (rows, _) = interval_rows(&inside, &wav, &t, &cfg, None);
        assert!(rows[0].ends_with(",0,0,0,,,,,,"), "{}", rows[0]);
        // Over [0, 1) the 20% point is nearest 0.0 s, the 50% and 80% points
        // nearest 0.9 s.
        let whole = interval_tier("v", 1.0, &[(0.0, 1.0, "v")]);
        let (rows, _) = interval_rows(&whole, &wav, &t, &cfg, None);
        assert!(
            rows[0].ends_with(",200.000,220.000,220.000,60.000,62.000,62.000"),
            "{}",
            rows[0]
        );
    }

    #[test]
    fn moments_use_the_middle_half_whatever_mid50_says() {
        // At 8192 Hz the middle half of [0.125, 0.375] is samples 1536..2560:
        // two equal tones on 8 Hz bins there, a 3 kHz tone elsewhere.
        let sr = 8192u32;
        let tone = |f: f64, n: usize| (2.0 * std::f64::consts::PI * f * n as f64 / sr as f64).sin();
        let samples: Vec<f64> = (0..4096)
            .map(|n| {
                if (1536..2560).contains(&n) {
                    0.4 * (tone(1000.0, n) + tone(2000.0, n))
                } else {
                    0.9 * tone(3000.0, n)
                }
            })
            .collect();
        let wav = wav::WavData {
            sample_rate: sr,
            channels: 1,
            samples,
        };
        let t = tracks(vec![], vec![], vec![]);
        let tier = interval_tier("s", 0.5, &[(0.125, 0.375, "s")]);
        for mid50 in [false, true] {
            let cfg = MeasureConfig {
                moments: true,
                mid50,
                ..config()
            };
            let (rows, _) = interval_rows(&tier, &wav, &t, &cfg, None);
            let f: Vec<f64> = rows[0]
                .rsplit(',')
                .take(4)
                .map(|v| v.parse().unwrap())
                .collect();
            let (kurtosis, skewness, sd, cog) = (f[0], f[1], f[2], f[3]);
            // Two equal lines: midpoint, half the distance, symmetric, 1 - 3.
            assert!((cog - 1500.0).abs() < 1e-3, "mid50 {mid50}: {}", rows[0]);
            assert!((sd - 500.0).abs() < 1e-3, "mid50 {mid50}: {}", rows[0]);
            assert!(skewness.abs() < 1e-4, "mid50 {mid50}: {}", rows[0]);
            assert!((kurtosis + 2.0).abs() < 1e-4, "mid50 {mid50}: {}", rows[0]);
        }
    }

    #[test]
    fn moments_of_an_empty_middle_half_are_blank() {
        let t = tracks(vec![], vec![], vec![]);
        let cfg = MeasureConfig {
            moments: true,
            ..config()
        };
        // 1 s of audio at 100 Hz: [1.0, 2.0] starts past the end, and a
        // zero-length interval has an empty middle half.
        let tier = interval_tier("v", 2.0, &[(0.5, 0.5, "zero"), (1.0, 2.0, "after")]);
        let (rows, _) = interval_rows(&tier, &silent(100, 100), &t, &cfg, None);
        assert_eq!(rows.len(), 2);
        for r in &rows {
            assert!(r.ends_with(",0,0,0,,,,"), "{r}");
        }
    }

    #[test]
    fn join_label_comes_from_the_interval_containing_the_midpoint() {
        let t = tracks(vec![], vec![], vec![]);
        let words = interval_tier("words", 0.8, &[(0.0, 0.5, "a,b"), (0.5, 0.8, "c")]);
        let phones = interval_tier(
            "phones",
            1.0,
            &[(0.0, 0.4, "x"), (0.4, 1.0, "y"), (0.85, 0.95, "z")],
        );
        let cfg = MeasureConfig {
            join: Some("words".into()),
            ..config()
        };
        let (rows, _) = interval_rows(&phones, &silent(100, 100), &t, &cfg, Some(&words));
        let joined: Vec<&str> = rows
            .iter()
            .map(|r| r.rsplit_once(",0,0,0,").unwrap().1)
            .collect();
        // x's midpoint 0.2 s is in "a,b" (escaped); y's 0.7 s in "c"; z's
        // 0.9 s is past the words tier.
        assert_eq!(joined, vec!["\"a,b\"", "c", ""]);
    }

    #[test]
    fn rel_tier_distances_are_blank_outside_and_in_gaps() {
        let t = tracks(
            vec![0.1, 0.3, 0.5, 0.7],
            vec![200.0, 0.0, 210.0, 220.0],
            vec![60.0, 61.0, 62.0, 63.0],
        );
        let phones = interval_tier("phones", 0.5, &[(0.0, 0.2, "p"), (0.3, 0.5, "a")]);
        let points = textgrid::PointTier {
            name: "pts".into(),
            xmin: 0.0,
            xmax: 1.0,
            points: [(0.1, "t1"), (0.25, "gap"), (0.5, "end"), (0.7, "after")]
                .iter()
                .map(|&(time, mark)| textgrid::Point {
                    time,
                    mark: mark.into(),
                })
                .collect(),
        };
        let cfg = MeasureConfig {
            rel_tier: Some("phones".into()),
            ..config()
        };
        let (rows, edited) = point_rows(&points, 1.0, &t, &cfg, Some(&phones));
        let tails: Vec<Vec<&str>> = rows
            .iter()
            .map(|r| r.split(',').skip(8).collect())
            .collect();
        assert_eq!(
            tails,
            vec![
                vec!["p", "0.100000", "0.100000"],
                vec!["", "", ""],
                vec!["a", "0.200000", "0.000000"],
                vec!["", "", ""],
            ]
        );
        // The frame nearest 0.25 s is the unvoiced one at 0.3 s.
        assert_eq!(rows[1], "pts,gap,0.250000,,61.000,,,,,,");
        assert_eq!(edited, vec![0, 0, 0, 0]);
    }

    #[test]
    fn point_rows_flag_the_edited_frame_nearest_each_point() {
        let mut t = tracks(
            vec![0.1, 0.3, 0.5],
            vec![200.0, 250.0, 200.0],
            vec![60.0; 3],
        );
        t.f0_edited = Some(vec![false, true, false]);
        let points = textgrid::PointTier {
            name: "pts".into(),
            xmin: 0.0,
            xmax: 1.0,
            points: [(0.12, "a"), (0.32, "b"), (0.9, "c")]
                .iter()
                .map(|&(time, mark)| textgrid::Point {
                    time,
                    mark: mark.into(),
                })
                .collect(),
        };
        let (rows, edited) = point_rows(&points, 1.0, &t, &config(), None);
        assert_eq!(edited, vec![0, 1, 0]);
        assert_eq!(rows[1], "pts,b,0.320000,250.000,60.000,,,");
    }

    #[test]
    fn sibling_textgrid_strips_either_case_of_the_wav_extension() {
        let dir = temp_dir("sibling");
        let grid = dir.join("take.TextGrid");
        std::fs::write(&grid, "").unwrap();
        let base = dir.to_string_lossy().into_owned();
        let want = Some(grid.to_string_lossy().into_owned());
        assert_eq!(sibling_textgrid(&format!("{base}/take.wav")), want);
        assert_eq!(sibling_textgrid(&format!("{base}/take.WAV")), want);
        assert_eq!(sibling_textgrid(&format!("{base}/take.Wav")), want);
        assert_eq!(sibling_textgrid(&format!("{base}/other.wav")), None);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn interval_tier_lookup_skips_point_tiers() {
        let tg = textgrid::TextGrid {
            xmin: 0.0,
            xmax: 1.0,
            tiers: vec![
                textgrid::Tier::Point(textgrid::PointTier {
                    name: "p".into(),
                    xmin: 0.0,
                    xmax: 1.0,
                    points: vec![],
                }),
                textgrid::Tier::Interval(tier()),
            ],
        };
        assert_eq!(
            find_interval_tier(&tg, "words", "--join").unwrap().name,
            "words"
        );
        assert_eq!(
            find_interval_tier(&tg, "p", "--join").unwrap_err(),
            "no interval tier named \"p\" (--join)"
        );
        assert_eq!(
            find_interval_tier(&tg, "nope", "--rel-tier").unwrap_err(),
            "no interval tier named \"nope\" (--rel-tier)"
        );
    }

    #[test]
    fn measure_file_chooses_tiers_and_reports_missing_ones() {
        let dir = temp_dir("measure-file");
        let wav_path = dir.join("take.wav").to_string_lossy().into_owned();
        let grid_path = dir.join("take.TextGrid").to_string_lossy().into_owned();
        wav::write_wav_16(&wav_path, &vec![0.0; 16000], 16000).unwrap();
        let points = textgrid::Tier::Point(textgrid::PointTier {
            name: "marks".into(),
            xmin: 0.0,
            xmax: 1.0,
            points: vec![textgrid::Point {
                time: 0.5,
                mark: "m".into(),
            }],
        });
        let only_points = textgrid::TextGrid {
            xmin: 0.0,
            xmax: 1.0,
            tiers: vec![points.clone()],
        };
        textgrid::write_file(&grid_path, &only_points).unwrap();
        let err = measure_file(&wav_path, &grid_path, &config())
            .err()
            .unwrap();
        assert_eq!(err, format!("{grid_path} has no interval tier"));
        let named = MeasureConfig {
            tier: Some("marks".into()),
            ..config()
        };
        let m = measure_file(&wav_path, &grid_path, &named).unwrap();
        assert!(m.is_point);
        assert_eq!(m.rows.len(), 1);
        assert!(m.edited.is_none());
        let missing = MeasureConfig {
            tier: Some("words".into()),
            ..config()
        };
        let err = measure_file(&wav_path, &grid_path, &missing).err().unwrap();
        assert_eq!(err, format!("no tier named \"words\" in {grid_path}"));
        let both = textgrid::TextGrid {
            xmin: 0.0,
            xmax: 1.0,
            tiers: vec![points, textgrid::Tier::Interval(tier())],
        };
        textgrid::write_file(&grid_path, &both).unwrap();
        let m = measure_file(&wav_path, &grid_path, &config()).unwrap();
        assert!(!m.is_point);
        assert_eq!(m.rows.len(), 2);
        assert!(m.rows[0].starts_with("words,casa,"));
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
