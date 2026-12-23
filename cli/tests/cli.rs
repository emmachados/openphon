//! End-to-end tests of the `openphon` binary on synthetic fixtures, each in
//! its own temp directory. A frame's time is its first sample plus half its
//! length.

use std::f64::consts::PI;
use std::path::PathBuf;
use std::process::{Command, Output};
use std::sync::atomic::{AtomicUsize, Ordering};

use openphon_core::textgrid;

const SR: u32 = 16000;

// Fixtures

struct TempDir(PathBuf);

impl TempDir {
    fn new(tag: &str) -> TempDir {
        static COUNTER: AtomicUsize = AtomicUsize::new(0);
        let n = COUNTER.fetch_add(1, Ordering::SeqCst);
        let dir = std::env::temp_dir().join(format!(
            "openphon-cli-test-{}-{tag}-{n}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        TempDir(dir)
    }

    fn file(&self, name: &str) -> String {
        self.0.join(name).to_string_lossy().into_owned()
    }

    fn dir(&self) -> String {
        self.0.to_string_lossy().into_owned()
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn wav_bytes_with_rate_field(rate_field: u32, channels: u16, interleaved: &[i16]) -> Vec<u8> {
    let data_len = (interleaved.len() * 2) as u32;
    let mut b = Vec::new();
    b.extend_from_slice(b"RIFF");
    b.extend_from_slice(&(36 + data_len).to_le_bytes());
    b.extend_from_slice(b"WAVE");
    b.extend_from_slice(b"fmt ");
    b.extend_from_slice(&16u32.to_le_bytes());
    b.extend_from_slice(&1u16.to_le_bytes());
    b.extend_from_slice(&channels.to_le_bytes());
    b.extend_from_slice(&rate_field.to_le_bytes());
    b.extend_from_slice(&(rate_field * 2 * channels as u32).to_le_bytes());
    b.extend_from_slice(&(2 * channels).to_le_bytes());
    b.extend_from_slice(&16u16.to_le_bytes());
    b.extend_from_slice(b"data");
    b.extend_from_slice(&data_len.to_le_bytes());
    for s in interleaved {
        b.extend_from_slice(&s.to_le_bytes());
    }
    b
}

fn write_wav(path: &str, sample_rate: u32, channels: u16, interleaved: &[i16]) {
    std::fs::write(
        path,
        wav_bytes_with_rate_field(sample_rate, channels, interleaved),
    )
    .unwrap();
}

/// 16-bit codes; the reader decodes code k as k / 32768, so 0.5 is exact.
fn pcm(x: &[f64]) -> Vec<i16> {
    x.iter()
        .map(|v| (v * 32768.0).round().clamp(-32768.0, 32767.0) as i16)
        .collect()
}

/// Sine of an integer frequency whose periods repeat exactly.
fn sine(sr: u32, freq_hz: u32, amp: f64, n: usize) -> Vec<f64> {
    (0..n)
        .map(|i| {
            let cycle = ((freq_hz as u64 * i as u64) % sr as u64) as f64 / sr as f64;
            amp * (2.0 * PI * cycle).sin()
        })
        .collect()
}

/// Concatenated sine pieces (duration, frequency, amplitude), each from phase
/// 0.
fn pieces(sr: u32, parts: &[(f64, u32, f64)]) -> Vec<f64> {
    let mut out = Vec::new();
    for &(dur, f, a) in parts {
        let n = (dur * sr as f64).round() as usize;
        out.extend(sine(sr, f, a, n));
    }
    out
}

fn n_samples(dur_s: f64, sr: u32) -> usize {
    (dur_s * sr as f64).round() as usize
}

/// Impulse train through cascaded two-pole resonators, peak 0.3.
fn vowel(sr: u32, f0: u32, formants: &[(f64, f64)], dur_s: f64) -> Vec<f64> {
    let n = n_samples(dur_s, sr);
    let period = (sr / f0) as usize;
    let mut x: Vec<f64> = (0..n)
        .map(|i| if i % period == 0 { 1.0 } else { 0.0 })
        .collect();
    for &(f, bw) in formants {
        let r = (-PI * bw / sr as f64).exp();
        let (a1, a2) = (2.0 * r * (2.0 * PI * f / sr as f64).cos(), -r * r);
        let (mut y1, mut y2) = (0.0, 0.0);
        for v in x.iter_mut() {
            let y = *v + a1 * y1 + a2 * y2;
            y2 = y1;
            y1 = y;
            *v = y;
        }
    }
    let peak = x.iter().fold(0.0f64, |m, v| m.max(v.abs()));
    x.iter().map(|v| 0.3 * v / peak).collect()
}

const VOWEL_A: [(f64, f64); 3] = [(700.0, 80.0), (1220.0, 90.0), (2600.0, 120.0)];
const VOWEL_F0: u32 = 100;

/// The frame of a 0.3 s `VOWEL_A` at 0.145 s: every pole, with a spurious one
/// below 2600 Hz, and filtered. The bridge's `formants_match_the_command_line`
/// expects the same values.
const VOWEL_A_FRAME: usize = 12;
const VOWEL_A_EVERY_POLE: [f64; 5] = [717.100, 1217.199, 2046.346, 2613.969, 3875.632];
const VOWEL_A_FILTERED: [f64; 5] = [717.100, 1217.199, 2613.969, 0.0, 0.0];

enum Tier<'a> {
    Interval(&'a str, f64, f64, Vec<(f64, f64, &'a str)>),
    Point(&'a str, f64, f64, Vec<(f64, &'a str)>),
}

fn praat_quote(s: &str) -> String {
    format!("\"{}\"", s.replace('"', "\"\""))
}

/// Praat's long text form, with its trailing spaces.
fn textgrid_long(xmin: f64, xmax: f64, tiers: &[Tier]) -> String {
    let mut o = String::from("File type = \"ooTextFile\"\nObject class = \"TextGrid\"\n\n");
    o += &format!("xmin = {xmin} \nxmax = {xmax} \n");
    if tiers.is_empty() {
        o += "tiers? <absent> \n";
        return o;
    }
    o += &format!("tiers? <exists> \nsize = {} \nitem []: \n", tiers.len());
    for (i, tier) in tiers.iter().enumerate() {
        o += &format!("    item [{}]:\n", i + 1);
        match tier {
            Tier::Interval(name, t0, t1, ivs) => {
                o += "        class = \"IntervalTier\" \n";
                o += &format!("        name = {} \n", praat_quote(name));
                o += &format!("        xmin = {t0} \n        xmax = {t1} \n");
                o += &format!("        intervals: size = {} \n", ivs.len());
                for (j, (a, b, text)) in ivs.iter().enumerate() {
                    o += &format!("        intervals [{}]:\n", j + 1);
                    o += &format!("            xmin = {a} \n            xmax = {b} \n");
                    o += &format!("            text = {} \n", praat_quote(text));
                }
            }
            Tier::Point(name, t0, t1, pts) => {
                o += "        class = \"TextTier\" \n";
                o += &format!("        name = {} \n", praat_quote(name));
                o += &format!("        xmin = {t0} \n        xmax = {t1} \n");
                o += &format!("        points: size = {} \n", pts.len());
                for (j, (t, mark)) in pts.iter().enumerate() {
                    o += &format!("        points [{}]:\n", j + 1);
                    o += &format!("            number = {t} \n");
                    o += &format!("            mark = {} \n", praat_quote(mark));
                }
            }
        }
    }
    o
}

/// Praat's short text form: one bare value per line.
fn textgrid_short(xmin: f64, xmax: f64, tiers: &[Tier]) -> String {
    let mut o = String::from("File type = \"ooTextFile\"\nObject class = \"TextGrid\"\n\n");
    o += &format!("{xmin}\n{xmax}\n<exists>\n{}\n", tiers.len());
    for tier in tiers {
        match tier {
            Tier::Interval(name, t0, t1, ivs) => {
                o += &format!(
                    "\"IntervalTier\"\n{}\n{t0}\n{t1}\n{}\n",
                    praat_quote(name),
                    ivs.len()
                );
                for (a, b, text) in ivs {
                    o += &format!("{a}\n{b}\n{}\n", praat_quote(text));
                }
            }
            Tier::Point(name, t0, t1, pts) => {
                o += &format!(
                    "\"TextTier\"\n{}\n{t0}\n{t1}\n{}\n",
                    praat_quote(name),
                    pts.len()
                );
                for (t, mark) in pts {
                    o += &format!("{t}\n{}\n", praat_quote(mark));
                }
            }
        }
    }
    o
}

fn utf16le_with_bom(text: &str) -> Vec<u8> {
    let mut b = vec![0xFF, 0xFE];
    for u in text.encode_utf16() {
        b.extend_from_slice(&u.to_le_bytes());
    }
    b
}

const LABEL_B: &str = "b, \"q\"\nline2";

/// The shared annotation: a point tier, then phones and words that end at
/// 0.6 s inside a 0.7 s grid.
fn take_tiers() -> Vec<Tier<'static>> {
    vec![
        Tier::Point(
            "bursts",
            0.0,
            0.7,
            vec![
                (0.15, "x"),
                (0.3, ""),
                (0.5, "y"),
                (0.6, "end"),
                (0.65, "z"),
            ],
        ),
        Tier::Interval(
            "phones",
            0.0,
            0.6,
            vec![
                (0.0, 0.1, ""),
                (0.1, 0.25, "a"),
                (0.25, 0.4, LABEL_B),
                (0.4, 0.6, ""),
            ],
        ),
        Tier::Interval(
            "words",
            0.0,
            0.6,
            vec![(0.0, 0.1, ""), (0.1, 0.4, "word"), (0.4, 0.6, "")],
        ),
    ]
}

/// `take.wav`: 0.7 s of a 0.5-amplitude 200 Hz sine, with `take.TextGrid`.
fn take(dir: &TempDir) -> String {
    let wav = dir.file("take.wav");
    write_wav(&wav, SR, 1, &pcm(&sine(SR, 200, 0.5, n_samples(0.7, SR))));
    std::fs::write(
        dir.file("take.TextGrid"),
        textgrid_long(0.0, 0.7, &take_tiers()),
    )
    .unwrap();
    wav
}

fn one_interval_grid(xmax: f64, label: &str) -> String {
    textgrid_long(
        0.0,
        xmax,
        &[Tier::Interval("p", 0.0, xmax, vec![(0.0, xmax, label)])],
    )
}

const EDITS_HEADER: &str =
    "# openphon pitch edits 1; time_step_s=0.01; f0_min_hz=75; f0_max_hz=600\ntime_s,f0_hz\n";

// Frame grids

/// Frames of `len` samples every `hop` samples, starting at sample 0, while
/// the whole frame fits; time is the centre sample over `rate`.
struct Grid {
    len: usize,
    hop: usize,
    n: usize,
    rate: f64,
}

impl Grid {
    fn new(n_signal: usize, len: usize, hop: usize, rate: f64) -> Grid {
        let n = if n_signal >= len {
            (n_signal - len) / hop + 1
        } else {
            0
        };
        Grid { len, hop, n, rate }
    }

    /// Twice the longest lag, ceil(sr / floor), plus the 33 lags that the
    /// interpolation reads.
    fn pitch(n_signal: usize, sr: u32, step: f64, floor: f64) -> Grid {
        let len = 2 * (sr as f64 / floor).ceil() as usize + 33;
        Grid::new(
            n_signal,
            len,
            (step * sr as f64).round() as usize,
            sr as f64,
        )
    }

    /// Intensity frames: 3.2 / min_pitch seconds.
    fn intensity(n_signal: usize, sr: u32, step: f64, min_pitch: f64) -> Grid {
        let len = (3.2 / min_pitch * sr as f64).round() as usize;
        Grid::new(
            n_signal,
            len,
            (step * sr as f64).round() as usize,
            sr as f64,
        )
    }

    /// Formant frames on the signal resampled to twice the ceiling, with a
    /// physical window twice the effective one.
    fn formant(n_signal: usize, sr: u32, step: f64, ceiling: f64, window: f64) -> Grid {
        let rate = 2.0 * ceiling;
        let n_work = (n_signal as f64 * rate / sr as f64).floor() as usize;
        let len = (2.0 * window * rate).round() as usize;
        Grid::new(n_work, len, (step * rate).round() as usize, rate)
    }

    /// Gaussian spectrogram frames: physical window twice the effective one.
    fn spectrogram(n_signal: usize, sr: u32, step: f64, window: f64) -> Grid {
        let len = (2.0 * window * sr as f64).round() as usize;
        Grid::new(
            n_signal,
            len,
            (step * sr as f64).round() as usize,
            sr as f64,
        )
    }

    fn time(&self, k: usize) -> f64 {
        (k * self.hop + self.len / 2) as f64 / self.rate
    }

    fn count_in(&self, a: f64, b: f64) -> usize {
        (0..self.n)
            .filter(|&k| self.time(k) >= a && self.time(k) < b)
            .count()
    }

    fn nearest(&self, t: f64) -> usize {
        (0..self.n)
            .min_by(|&a, &b| {
                (self.time(a) - t)
                    .abs()
                    .total_cmp(&(self.time(b) - t).abs())
            })
            .unwrap()
    }
}

/// Half the YIN lag-quantisation step at `f`.
fn yin_tol(f: f64, sr: u32) -> f64 {
    let sr = sr as f64;
    f - sr / (sr / f + 0.5)
}

/// dB re 2e-5 Pa of a sine of amplitude `amp`. The Hann window changes it by
/// under 4e-4 dB for the tones used here.
fn sine_db(amp: f64) -> f64 {
    20.0 * (amp / 2f64.sqrt() / 2e-5).log10()
}

// Running the binary and reading its output

fn openphon(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_openphon"))
        .args(args)
        .output()
        .expect("run openphon")
}

fn text(bytes: &[u8]) -> String {
    String::from_utf8(bytes.to_vec()).expect("UTF-8 output")
}

fn ok(args: &[&str]) -> String {
    let out = openphon(args);
    assert!(
        out.status.success(),
        "{args:?} failed: {}",
        text(&out.stderr)
    );
    text(&out.stdout)
}

/// Asserts status 1, nothing on stdout, and the message then the usage on
/// stderr; returns the message line.
fn fails(args: &[&str]) -> String {
    let out = openphon(args);
    let err = text(&out.stderr);
    assert_eq!(out.status.code(), Some(1), "{args:?}: {err}");
    assert!(out.stdout.is_empty(), "{args:?} wrote to stdout");
    assert!(err.starts_with("error: "), "{args:?}: {err}");
    assert!(
        err.contains("openphon <command> [options] <file>"),
        "{args:?}: no usage after the error"
    );
    err.lines().next().unwrap().to_string()
}

/// Status 101 and "panicked" come from the Rust runtime.
fn assert_no_panic(args: &[&str]) {
    let out = openphon(args);
    let err = text(&out.stderr);
    assert_ne!(out.status.code(), Some(101), "{args:?} panicked: {err}");
    assert!(!err.contains("panicked"), "{args:?} panicked: {err}");
    if !out.status.success() {
        assert!(err.starts_with("error: "), "{args:?}: {err}");
    }
}

/// RFC 4180 records: quoted fields may hold commas, quotes and newlines.
fn csv(text: &str) -> Vec<Vec<String>> {
    let mut records = Vec::new();
    let mut record = Vec::new();
    let mut field = String::new();
    let mut quoted = false;
    let mut chars = text.chars().peekable();
    while let Some(c) = chars.next() {
        if quoted {
            if c == '"' {
                if chars.peek() == Some(&'"') {
                    field.push('"');
                    chars.next();
                } else {
                    quoted = false;
                }
            } else {
                field.push(c);
            }
            continue;
        }
        match c {
            '"' if field.is_empty() => quoted = true,
            ',' => record.push(std::mem::take(&mut field)),
            '\n' => {
                record.push(std::mem::take(&mut field));
                records.push(std::mem::take(&mut record));
            }
            _ => field.push(c),
        }
    }
    assert!(!quoted, "unterminated quoted field");
    assert!(
        field.is_empty() && record.is_empty(),
        "CSV does not end with a newline"
    );
    records
}

struct Table {
    header: Vec<String>,
    rows: Vec<Vec<String>>,
}

impl Table {
    fn parse(text: &str) -> Table {
        let mut records = csv(text);
        assert!(!records.is_empty(), "empty CSV");
        let header = records.remove(0);
        for (i, r) in records.iter().enumerate() {
            assert_eq!(r.len(), header.len(), "row {i} has {} fields", r.len());
        }
        Table {
            header,
            rows: records,
        }
    }

    fn col(&self, name: &str) -> usize {
        self.header
            .iter()
            .position(|h| h == name)
            .unwrap_or_else(|| panic!("no column {name} in {:?}", self.header))
    }

    fn get(&self, row: usize, name: &str) -> &str {
        &self.rows[row][self.col(name)]
    }

    fn num(&self, row: usize, name: &str) -> f64 {
        num(self.get(row, name))
    }

    fn column(&self, name: &str) -> Vec<f64> {
        let c = self.col(name);
        self.rows.iter().map(|r| num(&r[c])).collect()
    }
}

fn num(s: &str) -> f64 {
    s.parse()
        .unwrap_or_else(|_| panic!("'{s}' is not a number"))
}

fn assert_near(got: f64, want: f64, tol: f64, what: &str) {
    assert!(
        (got - want).abs() <= tol,
        "{what}: got {got}, want {want} +- {tol}"
    );
}

fn median(mut v: Vec<f64>) -> f64 {
    v.sort_by(|a, b| a.total_cmp(b));
    let m = v.len() / 2;
    if v.len() % 2 == 0 {
        (v[m - 1] + v[m]) / 2.0
    } else {
        v[m]
    }
}

const INTERVAL_HEADER: [&str; 14] = [
    "tier",
    "label",
    "tmin_s",
    "tmax_s",
    "duration_s",
    "mean_f0_hz",
    "median_f0_hz",
    "f1_mid_hz",
    "f2_mid_hz",
    "f3_mid_hz",
    "mean_intensity_db",
    "f0_frames",
    "voiced_f0_frames",
    "intensity_frames",
];

const POINT_HEADER: [&str; 8] = [
    "tier",
    "label",
    "time_s",
    "f0_hz",
    "intensity_db",
    "f1_hz",
    "f2_hz",
    "f3_hz",
];

// Command line, help and errors

#[test]
fn help_prints_usage_on_stdout_and_exits_zero() {
    for flag in ["help", "--help", "-h"] {
        let out = openphon(&[flag]);
        assert!(out.status.success(), "{flag}");
        assert!(out.stderr.is_empty(), "{flag}");
        let usage = text(&out.stdout);
        assert!(usage.starts_with("openphon <command> [options] <file>"));
        for cmd in [
            "info",
            "pitch",
            "intensity",
            "voice",
            "formants",
            "spectrogram",
            "textgrid",
            "measure",
        ] {
            assert!(usage.contains(&format!("\n  {cmd} <")), "{cmd} not in help");
        }
        for opt in [
            "--mid50",
            "--contour",
            "--moments",
            "--join",
            "--rel-tier",
            "--ignore-pitch-edits",
            "--max-freq",
            "--raw",
            "--bandwidth-filter",
            "--praat-grid",
            "--write",
            "--out",
        ] {
            assert!(usage.contains(opt), "{opt} not in help");
        }
    }
}

#[test]
fn no_command_is_an_error() {
    assert_eq!(fails(&[]), "error: no command given");
}

#[test]
fn unknown_command_is_an_error() {
    assert_eq!(
        fails(&["frobnicate", "x.wav"]),
        "error: unknown command 'frobnicate'"
    );
}

#[test]
fn missing_input_file_argument_is_an_error() {
    for cmd in [
        "info",
        "pitch",
        "intensity",
        "voice",
        "formants",
        "spectrogram",
        "textgrid",
        "measure",
    ] {
        assert_eq!(fails(&[cmd]), "error: missing input file", "{cmd}");
    }
}

#[test]
fn unknown_option_is_rejected_including_another_commands_flag() {
    let dir = TempDir::new("unknown-option");
    let wav = take(&dir);
    assert_eq!(
        fails(&["pitch", &wav, "--bogus", "1"]),
        "error: unknown option --bogus"
    );
    assert_eq!(
        fails(&["pitch", &wav, "--raw"]),
        "error: unknown option --raw"
    );
    assert_eq!(
        fails(&["info", &wav, "--step", "0.01"]),
        "error: unknown option --step"
    );
    assert_eq!(
        fails(&["spectrogram", &wav, "--tier", "phones"]),
        "error: unknown option --tier"
    );
}

#[test]
fn option_without_value_is_rejected() {
    let dir = TempDir::new("no-value");
    let wav = take(&dir);
    assert_eq!(
        fails(&["pitch", &wav, "--step"]),
        "error: --step needs a value"
    );
    assert_eq!(
        fails(&["measure", &wav, "--tier"]),
        "error: --tier needs a value"
    );
}

#[test]
fn second_positional_argument_is_rejected() {
    let dir = TempDir::new("two-files");
    let wav = take(&dir);
    assert_eq!(
        fails(&["pitch", &wav, "other.wav"]),
        "error: unexpected argument 'other.wav'"
    );
}

#[test]
fn non_numeric_option_values_are_rejected_with_the_value() {
    let dir = TempDir::new("bad-numbers");
    let wav = take(&dir);
    let cases: [(&str, &str, &str, &str); 12] = [
        ("pitch", "--step", "abc", "is not a number"),
        ("pitch", "--floor", "7O", "is not a number"),
        ("pitch", "--ceiling", "", "is not a number"),
        ("intensity", "--min-pitch", "low", "is not a number"),
        ("voice", "--floor", "x", "is not a number"),
        ("formants", "--max", "3.5", "is not an integer"),
        ("formants", "--max", "-1", "is not an integer"),
        ("formants", "--ceiling", "5k", "is not a number"),
        ("formants", "--window", "25ms", "is not a number"),
        ("spectrogram", "--max-freq", "5 kHz", "is not a number"),
        ("spectrogram", "--pre-emphasis", "on", "is not a number"),
        ("measure", "--step", "1/100", "is not a number"),
    ];
    for (cmd, flag, value, why) in cases {
        let msg = fails(&[cmd, &wav, flag, value]);
        assert_eq!(
            msg,
            format!("error: {flag}: '{value}' {why}"),
            "{cmd} {flag} {value}"
        );
    }
}

#[test]
fn nonexistent_input_is_reported_with_its_path() {
    let dir = TempDir::new("missing");
    let missing = dir.file("nothing-here.wav");
    for cmd in [
        "info",
        "pitch",
        "intensity",
        "voice",
        "formants",
        "spectrogram",
    ] {
        let msg = fails(&[cmd, &missing]);
        assert!(
            msg.starts_with(&format!("error: {missing}: ")),
            "{cmd}: {msg}"
        );
    }
    let grid = dir.file("nothing-here.TextGrid");
    let msg = fails(&["textgrid", &grid]);
    assert!(msg.starts_with(&format!("error: {grid}: ")), "{msg}");
}

#[test]
fn malformed_wav_files_are_rejected_with_the_reason() {
    let dir = TempDir::new("bad-wav");
    let good = wav_bytes_with_rate_field(SR, 1, &[0, 100, -100, 200]);
    let mut eight_bit = good.clone();
    eight_bit[34] = 8;
    let mut tag85 = good.clone();
    tag85[20] = 85;
    let mut zero_channels = good.clone();
    zero_channels[22] = 0;
    let mut no_data = good[..36].to_vec();
    no_data[4..8].copy_from_slice(&28u32.to_le_bytes());
    let mut no_fmt = b"RIFF\x0c\0\0\0WAVE".to_vec();
    no_fmt.extend_from_slice(&good[36..]);
    let cases: [(&str, Vec<u8>, &str); 8] = [
        ("empty", Vec::new(), "not a RIFF/WAVE file"),
        (
            "ogg",
            b"OggS\0\x02\0\0\0\0\0\0\0\0".to_vec(),
            "not a RIFF/WAVE file",
        ),
        (
            "text",
            b"time_s,f0_hz\n0.1,200\n".to_vec(),
            "not a RIFF/WAVE file",
        ),
        ("no-fmt", no_fmt, "missing fmt chunk"),
        ("no-data", no_data, "missing data chunk"),
        ("8bit", eight_bit, "unsupported bit depth 8"),
        ("tag85", tag85, "unsupported audio format tag 85"),
        ("zero-ch", zero_channels, "zero channels"),
    ];
    for (name, bytes, reason) in cases {
        let path = dir.file(&format!("{name}.wav"));
        std::fs::write(&path, bytes).unwrap();
        for cmd in ["info", "pitch", "formants"] {
            let msg = fails(&[cmd, &path]);
            assert!(msg.contains(&path), "{name}/{cmd}: {msg}");
            assert!(msg.contains(reason), "{name}/{cmd}: {msg}");
        }
    }
}

#[test]
fn out_writes_the_bytes_of_stdout() {
    let dir = TempDir::new("out");
    let wav = take(&dir);
    for cmd in [
        "info",
        "pitch",
        "intensity",
        "formants",
        "spectrogram",
        "voice",
        "measure",
    ] {
        let expected = ok(&[cmd, &wav]);
        let dest = dir.file(&format!("{cmd}.out"));
        let out = openphon(&[cmd, &wav, "--out", &dest]);
        assert!(out.status.success(), "{cmd}");
        assert!(out.stdout.is_empty(), "{cmd} wrote to stdout with --out");
        assert_eq!(std::fs::read_to_string(&dest).unwrap(), expected, "{cmd}");
    }
}

#[test]
fn output_never_overwrites_an_input_file() {
    let dir = TempDir::new("out-input");
    let wav = take(&dir);
    write_take_edits(&dir);
    let (grid, edits) = (dir.file("take.TextGrid"), dir.file("take.pitchedits.csv"));
    let inputs = [wav.as_str(), &grid, &edits];
    let before: Vec<Vec<u8>> = inputs.iter().map(|p| std::fs::read(p).unwrap()).collect();
    // Another spelling of the recording's path.
    let same = format!("{}/./take.wav", dir.dir());
    let mut calls = vec![
        vec!["measure", &wav, "--out", &grid],
        vec!["measure", &wav, "--out", &edits],
        vec!["voice", &wav, "--out", &edits],
        vec!["textgrid", &grid, "--out", &grid],
        vec!["textgrid", &grid, "--write", &grid],
        vec!["pitch", &wav, "--out", &same],
    ];
    for cmd in [
        "info",
        "pitch",
        "intensity",
        "formants",
        "spectrogram",
        "voice",
        "measure",
    ] {
        calls.push(vec![cmd, &wav, "--out", &wav]);
    }
    let folder = dir.dir();
    for target in inputs {
        calls.push(vec!["measure", &folder, "--out", target]);
    }
    for args in calls {
        let msg = fails(&args);
        assert!(msg.contains("is an input file"), "{args:?}: {msg}");
    }
    for (path, bytes) in inputs.iter().zip(before) {
        assert!(std::fs::read(path).unwrap() == bytes, "{path} changed");
    }
}

#[test]
fn out_to_a_missing_directory_is_an_error() {
    let dir = TempDir::new("out-missing");
    let wav = take(&dir);
    let dest = dir.file("no/such/dir/p.csv");
    let msg = fails(&["pitch", &wav, "--out", &dest]);
    assert!(
        msg.starts_with(&format!("error: writing {dest}: ")),
        "{msg}"
    );
}

// Degenerate values reach the core unchecked.

#[test]
fn pitch_zero_floor_is_reported_without_panicking() {
    let dir = TempDir::new("floor0");
    let wav = take(&dir);
    assert_no_panic(&["pitch", &wav, "--floor", "0"]);
}

#[test]
fn pitch_infinite_step_is_reported_without_panicking() {
    let dir = TempDir::new("step-inf");
    let wav = take(&dir);
    assert_no_panic(&["pitch", &wav, "--step", "inf"]);
}

#[test]
fn formants_window_shorter_than_lpc_order() {
    let dir = TempDir::new("burg-order");
    let wav = take(&dir);
    // 2 * 300 coefficients against a 550-sample window. A zero window becomes
    // 4 samples, against 10 coefficients.
    assert_no_panic(&["formants", &wav, "--max", "300"]);
    assert_no_panic(&["formants", &wav, "--window", "0"]);
}

#[test]
fn formants_zero_ceiling_is_reported_without_panicking() {
    let dir = TempDir::new("ceiling0");
    let wav = take(&dir);
    assert_no_panic(&["formants", &wav, "--ceiling", "0"]);
}

#[test]
fn early_closed_pipe_is_no_error() {
    use std::io::Read as _;
    let dir = TempDir::new("pipe");
    let wav = take(&dir);
    // Far more than a pipe buffers.
    let mut child = std::process::Command::new(env!("CARGO_BIN_EXE_openphon"))
        .args(["spectrogram", &wav])
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped())
        .spawn()
        .unwrap();
    let mut first = [0u8; 16];
    child.stdout.take().unwrap().read_exact(&mut first).unwrap();
    let out = child.wait_with_output().unwrap();
    assert_eq!(&first[..7], b"time_s,");
    assert!(out.status.success(), "{}", text(&out.stderr));
    assert!(out.stderr.is_empty(), "{}", text(&out.stderr));
}

#[test]
fn numeric_options_outside_the_app_ranges_are_rejected() {
    let dir = TempDir::new("ranges");
    let wav = take(&dir);
    for (args, message) in [
        (
            vec!["pitch", "--floor", "0"],
            "--floor must be between 30 and 800",
        ),
        (
            vec!["pitch", "--step", "-0.01"],
            "--step must be between 0.001 and 0.1",
        ),
        (
            vec!["pitch", "--floor", "nan"],
            "--floor must be between 30 and 800",
        ),
        (
            vec!["voice", "--ceiling", "3000"],
            "--ceiling must be between 60 and 2000",
        ),
        (
            vec!["measure", "--step", "inf"],
            "--step must be between 0.001 and 0.1",
        ),
        (
            vec!["intensity", "--min-pitch", "0"],
            "--min-pitch must be between 30 and 600",
        ),
        (
            vec!["formants", "--max", "7"],
            "--max must be between 3 and 6",
        ),
        (
            vec!["formants", "--ceiling", "0"],
            "--ceiling must be between 3000 and 11000",
        ),
        (
            vec!["formants", "--window", "0"],
            "--window must be greater than 0 and at most 1",
        ),
        (
            vec!["formants", "--window", "1.5"],
            "--window must be greater than 0 and at most 1",
        ),
        (
            vec!["formants", "--pre-emphasis", "-1"],
            "--pre-emphasis must be at least 0",
        ),
        (
            vec!["spectrogram", "--max-freq", "100"],
            "--max-freq must be between 500 and 22050",
        ),
        (
            vec!["spectrogram", "--step", "0"],
            "--step must be between 0.0005 and 0.05",
        ),
    ] {
        let mut full = args.clone();
        full.push(&wav);
        let out = openphon(&full);
        assert_eq!(out.status.code(), Some(1), "{full:?}");
        assert!(
            text(&out.stderr).starts_with(&format!("error: {message}")),
            "{full:?}: {}",
            text(&out.stderr)
        );
    }
}

#[test]
fn pitch_ceiling_must_exceed_the_floor() {
    let dir = TempDir::new("floor-ceiling");
    let wav = take(&dir);
    for cmd in ["pitch", "voice", "measure"] {
        let out = openphon(&[cmd, "--floor", "300", "--ceiling", "300", &wav]);
        assert_eq!(out.status.code(), Some(1), "{cmd}");
        assert!(
            text(&out.stderr).starts_with("error: --ceiling must be greater than --floor"),
            "{cmd}"
        );
    }
    ok(&["pitch", "--floor", "30", "--ceiling", "2000", &wav]);
}

#[test]
fn zero_sample_rate_wav_is_reported_without_panicking() {
    let dir = TempDir::new("sr0");
    let wav = dir.file("sr0.wav");
    let samples = pcm(&sine(SR, 200, 0.5, 3200));
    std::fs::write(&wav, wav_bytes_with_rate_field(0, 1, &samples)).unwrap();
    std::fs::write(dir.file("sr0.TextGrid"), one_interval_grid(0.2, "a")).unwrap();
    assert_no_panic(&["formants", &wav]);
    assert_no_panic(&["measure", &wav]);
}

// info

#[test]
fn info_reports_format_and_tone_summary() {
    let dir = TempDir::new("info");
    let wav = dir.file("tone.wav");
    let n = n_samples(0.5, SR);
    write_wav(&wav, SR, 1, &pcm(&sine(SR, 200, 0.5, n)));
    let out = ok(&["info", &wav]);
    let lines: Vec<&str> = out.lines().collect();
    assert_eq!(lines.len(), 5, "{out}");
    assert_eq!(
        lines[0],
        format!("{wav}: 16000 Hz, 1 ch, 8000 samples, 0.500 s")
    );
    // Code 16384 decodes to exactly 0.5.
    assert_eq!(lines[1], "peak |sample| = 0.5000");
    let f0 = Grid::pitch(n, SR, 0.01, 75.0);
    // A stationary tone is voiced in every frame.
    assert_eq!(
        lines[2],
        format!("F0: {} frames, {} voiced (100%)", f0.n, f0.n)
    );
    let median: f64 = num(lines[3]
        .strip_prefix("F0 median = ")
        .and_then(|s| s.strip_suffix(" Hz"))
        .unwrap());
    assert_near(median, 200.0, yin_tol(200.0, SR) + 0.05, "median");
    let int = Grid::intensity(n, SR, 0.01, 100.0);
    let rest = lines[4]
        .strip_prefix(&format!("intensity: {} frames, max ", int.n))
        .and_then(|s| s.strip_suffix(" dB"))
        .unwrap_or_else(|| panic!("{}", lines[4]));
    assert_near(num(rest), sine_db(0.5), 0.05 + 0.002, "max dB");
}

#[test]
fn info_mixes_channels_down_before_reporting() {
    let dir = TempDir::new("info-stereo");
    let wav = dir.file("stereo.wav");
    let left = pcm(&sine(SR, 200, 0.5, 4000));
    let interleaved: Vec<i16> = left.iter().flat_map(|&l| [l, 0]).collect();
    write_wav(&wav, SR, 2, &interleaved);
    let out = ok(&["info", &wav]);
    let lines: Vec<&str> = out.lines().collect();
    assert_eq!(
        lines[0],
        format!("{wav}: 16000 Hz, 2 ch, 4000 samples, 0.250 s")
    );
    // (0.5 + 0) / 2.
    assert_eq!(lines[1], "peak |sample| = 0.2500");
}

#[test]
fn info_on_silence_has_no_median_and_floor_intensity() {
    let dir = TempDir::new("info-silence");
    let wav = dir.file("silence.wav");
    write_wav(&wav, SR, 1, &vec![0; 8000]);
    let out = ok(&["info", &wav]);
    let lines: Vec<&str> = out.lines().collect();
    assert_eq!(lines.len(), 4, "{out}");
    assert_eq!(lines[1], "peak |sample| = 0.0000");
    assert!(lines[2].ends_with(" 0 voiced (0%)"), "{}", lines[2]);
    assert!(!out.contains("F0 median"));
    // Digital silence reads -300 dB.
    assert!(lines[3].ends_with("max -300.0 dB"), "{}", lines[3]);
}

// pitch

#[test]
fn pitch_csv_grid_and_values() {
    let dir = TempDir::new("pitch");
    let wav = dir.file("tone.wav");
    let n = n_samples(0.5, SR);
    write_wav(&wav, SR, 1, &pcm(&sine(SR, 200, 0.5, n)));
    let t = Table::parse(&ok(&["pitch", &wav]));
    assert_eq!(t.header, ["time_s", "f0_hz"]);
    let grid = Grid::pitch(n, SR, 0.01, 75.0);
    assert_eq!(t.rows.len(), grid.n);
    for (k, f0) in t.column("f0_hz").iter().enumerate() {
        assert_eq!(t.get(k, "time_s"), format!("{:.6}", grid.time(k)));
        assert_near(*f0, 200.0, yin_tol(200.0, SR), "f0");
    }
}

#[test]
fn pitch_step_and_floor_change_the_grid() {
    let dir = TempDir::new("pitch-grid");
    let wav = dir.file("tone.wav");
    let n = n_samples(0.5, SR);
    write_wav(&wav, SR, 1, &pcm(&sine(SR, 200, 0.5, n)));
    for (step, floor) in [(0.005, 75.0), (0.01, 100.0), (0.02, 150.0)] {
        let t = Table::parse(&ok(&[
            "pitch",
            &wav,
            "--step",
            &step.to_string(),
            "--floor",
            &floor.to_string(),
        ]));
        let grid = Grid::pitch(n, SR, step, floor);
        assert_eq!(t.rows.len(), grid.n, "step {step} floor {floor}");
        assert_eq!(t.get(0, "time_s"), format!("{:.6}", grid.time(0)));
        let last = grid.n - 1;
        assert_eq!(t.get(last, "time_s"), format!("{:.6}", grid.time(last)));
    }
}

#[test]
fn pitch_values_stay_inside_floor_and_ceiling() {
    let dir = TempDir::new("pitch-range");
    let wav = dir.file("tone.wav");
    write_wav(&wav, SR, 1, &pcm(&sine(SR, 200, 0.5, 8000)));
    // 200 Hz is above the ceiling; its 100 Hz subharmonic is in range.
    let t = Table::parse(&ok(&["pitch", &wav, "--ceiling", "150"]));
    for f in t.column("f0_hz") {
        assert!(f == 0.0 || (75.0..=150.0).contains(&f), "{f}");
    }
}

#[test]
fn pitch_of_silence_is_zero_in_every_frame() {
    let dir = TempDir::new("pitch-silence");
    let wav = dir.file("silence.wav");
    write_wav(&wav, SR, 1, &vec![0; 8000]);
    let t = Table::parse(&ok(&["pitch", &wav]));
    assert_eq!(t.rows.len(), Grid::pitch(8000, SR, 0.01, 75.0).n);
    assert!(t.rows.iter().all(|r| r[1] == "0.000"));
}

#[test]
fn pitch_of_a_short_file_is_header_only() {
    let dir = TempDir::new("pitch-short");
    let wav = dir.file("short.wav");
    // One YIN frame at 75 Hz is 428 samples.
    write_wav(&wav, SR, 1, &pcm(&sine(SR, 200, 0.5, 427)));
    assert_eq!(ok(&["pitch", &wav]), "time_s,f0_hz\n");
}

// intensity

#[test]
fn intensity_of_a_sine_is_its_rms_level() {
    let dir = TempDir::new("intensity");
    let wav = dir.file("tone.wav");
    let n = n_samples(0.5, SR);
    write_wav(&wav, SR, 1, &pcm(&sine(SR, 200, 0.5, n)));
    let t = Table::parse(&ok(&["intensity", &wav]));
    assert_eq!(t.header, ["time_s", "intensity_db"]);
    let grid = Grid::intensity(n, SR, 0.01, 100.0);
    assert_eq!(t.rows.len(), grid.n);
    for (k, db) in t.column("intensity_db").iter().enumerate() {
        assert_eq!(t.get(k, "time_s"), format!("{:.6}", grid.time(k)));
        assert_near(*db, sine_db(0.5), 0.002, "dB");
    }
}

#[test]
fn intensity_of_a_constant_is_its_level() {
    let dir = TempDir::new("intensity-dc");
    let wav = dir.file("dc.wav");
    write_wav(&wav, SR, 1, &vec![8192; 4000]);
    let t = Table::parse(&ok(&["intensity", &wav]));
    // Normalised Hann weights leave a constant's mean square unchanged.
    let want = 20.0 * (0.25f64 / 2e-5).log10();
    for db in t.column("intensity_db") {
        assert_near(db, want, 0.0006, "dB");
    }
}

#[test]
fn intensity_min_pitch_and_step_set_the_grid() {
    let dir = TempDir::new("intensity-grid");
    let wav = dir.file("tone.wav");
    let n = n_samples(0.5, SR);
    write_wav(&wav, SR, 1, &pcm(&sine(SR, 200, 0.5, n)));
    for (step, min_pitch) in [(0.01, 200.0), (0.02, 100.0), (0.005, 50.0)] {
        let t = Table::parse(&ok(&[
            "intensity",
            &wav,
            "--step",
            &step.to_string(),
            "--min-pitch",
            &min_pitch.to_string(),
        ]));
        let grid = Grid::intensity(n, SR, step, min_pitch);
        assert_eq!(t.rows.len(), grid.n, "step {step} min-pitch {min_pitch}");
        assert_eq!(t.get(0, "time_s"), format!("{:.6}", grid.time(0)));
    }
}

#[test]
fn intensity_of_silence_is_the_floor() {
    let dir = TempDir::new("intensity-silence");
    let wav = dir.file("silence.wav");
    write_wav(&wav, SR, 1, &vec![0; 8000]);
    let t = Table::parse(&ok(&["intensity", &wav]));
    assert!(t.rows.iter().all(|r| r[1] == "-300.000"));
}

// formants

fn write_vowel(dir: &TempDir, name: &str, dur_s: f64) -> String {
    let wav = dir.file(name);
    write_wav(&wav, SR, 1, &pcm(&vowel(SR, VOWEL_F0, &VOWEL_A, dur_s)));
    wav
}

#[test]
fn formants_header_and_column_count_follow_max() {
    let dir = TempDir::new("formants-columns");
    let wav = write_vowel(&dir, "a.wav", 0.5);
    let grid = Grid::formant(8000, SR, 0.01, 5500.0, 0.025);
    for (args, n) in [
        (vec![], 5usize),
        (vec!["--max", "3"], 3),
        (vec!["--max", "6"], 6),
    ] {
        let mut a = vec!["formants", wav.as_str()];
        a.extend(args);
        let t = Table::parse(&ok(&a));
        let mut want = vec!["time_s".to_string()];
        want.extend((1..=n).map(|i| format!("f{i}_hz")));
        assert_eq!(t.header, want);
        assert_eq!(t.rows.len(), grid.n);
        for k in 0..grid.n {
            assert_eq!(t.get(k, "time_s"), format!("{:.6}", grid.time(k)));
        }
    }
}

#[test]
fn formant_rows_ascend_and_pad_with_zeros() {
    let dir = TempDir::new("formants-order");
    let wav = write_vowel(&dir, "a.wav", 0.5);
    for extra in [None, Some("--raw")] {
        let mut a = vec!["formants", wav.as_str()];
        a.extend(extra);
        let t = Table::parse(&ok(&a));
        for row in &t.rows {
            let v: Vec<f64> = row[1..].iter().map(|s| num(s)).collect();
            let filled = v.iter().take_while(|&&f| f > 0.0).count();
            assert!(v[filled..].iter().all(|&f| f == 0.0), "{row:?}");
            assert!(v[..filled].windows(2).all(|w| w[0] < w[1]), "{row:?}");
            // The analysis band is (50, ceiling - 50) Hz.
            assert!(
                v[..filled].iter().all(|&f| f > 50.0 && f < 5450.0),
                "{row:?}"
            );
        }
    }
}

#[test]
fn formants_of_a_synthetic_vowel_are_near_its_resonances() {
    let dir = TempDir::new("formants-vowel");
    let wav = write_vowel(&dir, "a.wav", 0.5);
    let filtered = Table::parse(&ok(&["formants", &wav, "--bandwidth-filter"]));
    let every_pole = Table::parse(&ok(&["formants", &wav]));
    // LPC is pulled toward the nearest harmonic: at most F0 / 2 away.
    let tol = VOWEL_F0 as f64 / 2.0;
    for (i, &(f, _)) in VOWEL_A.iter().enumerate() {
        let got = median(filtered.column(&format!("f{}_hz", i + 1)));
        assert_near(got, f, tol, &format!("F{}", i + 1));
        // The extra poles are numbered with the rest: the resonance may be in
        // a later column.
        for row in &every_pole.rows {
            let near = row[1..].iter().any(|v| (num(v) - f).abs() <= tol);
            assert!(near, "no pole near {f}: {row:?}");
        }
    }
}

#[test]
fn formants_of_silence_are_zero_not_blank() {
    let dir = TempDir::new("formants-silence");
    let wav = dir.file("silence.wav");
    write_wav(&wav, SR, 1, &vec![0; 8000]);
    let t = Table::parse(&ok(&["formants", &wav]));
    assert!(!t.rows.is_empty());
    assert!(t.rows.iter().all(|r| r[1..].iter().all(|v| v == "0.000")));
}

#[test]
fn formants_report_every_pole_by_default() {
    let dir = TempDir::new("formants-default");
    let wav = write_vowel(&dir, "a.wav", 0.3);
    let default = ok(&["formants", &wav]);
    assert_eq!(default, ok(&["formants", &wav, "--raw"]));
    let filtered = ok(&["formants", &wav, "--bandwidth-filter"]);
    for (out, want) in [(&default, VOWEL_A_EVERY_POLE), (&filtered, VOWEL_A_FILTERED)] {
        let t = Table::parse(out);
        assert_eq!(t.get(VOWEL_A_FRAME, "time_s"), "0.145000");
        for (i, hz) in want.iter().enumerate() {
            let name = format!("f{}_hz", i + 1);
            assert_near(t.num(VOWEL_A_FRAME, &name), *hz, 0.1, &name);
        }
    }
    let message = fails(&["formants", &wav, "--raw", "--bandwidth-filter"]);
    assert!(message.contains("--raw cannot be combined"), "{message}");
}

#[test]
fn measure_and_formants_share_the_track() {
    let dir = TempDir::new("measure-filter");
    let wav = write_vowel(&dir, "a.wav", 0.3);
    std::fs::write(dir.file("a.TextGrid"), one_interval_grid(0.29, "v")).unwrap();
    for extra in [None, Some("--bandwidth-filter")] {
        let run = |cmd: &str| {
            let mut a = vec![cmd, wav.as_str()];
            a.extend(extra);
            Table::parse(&ok(&a))
        };
        let (track, measured) = (run("formants"), run("measure"));
        for k in 1..=3 {
            assert_eq!(
                measured.get(0, &format!("f{k}_mid_hz")),
                track.get(VOWEL_A_FRAME, &format!("f{k}_hz")),
                "F{k} {extra:?}"
            );
        }
    }
}

#[test]
fn formants_raw_reports_a_superset_of_the_filtered_candidates() {
    let dir = TempDir::new("formants-raw");
    let wav = write_vowel(&dir, "a.wav", 0.5);
    let filtered = Table::parse(&ok(&["formants", &wav, "--bandwidth-filter"]));
    let raw = Table::parse(&ok(&["formants", &wav, "--raw"]));
    assert_eq!(filtered.rows.len(), raw.rows.len());
    // The filter only removes poles.
    for (f, r) in filtered.rows.iter().zip(&raw.rows) {
        assert_eq!(f[0], r[0]);
        let count = |row: &Vec<String>| row[1..].iter().filter(|v| num(v) > 0.0).count();
        assert!(count(r) >= count(f), "{f:?} vs {r:?}");
        if num(&f[1]) > 0.0 {
            assert!(num(&r[1]) <= num(&f[1]), "{f:?} vs {r:?}");
        }
    }
}

#[test]
fn formants_max_changes_the_analysis_not_only_the_columns() {
    let dir = TempDir::new("formants-order-change");
    let wav = write_vowel(&dir, "a.wav", 0.5);
    let five = Table::parse(&ok(&["formants", &wav]));
    let three = Table::parse(&ok(&["formants", &wav, "--max", "3"]));
    let differs = five
        .rows
        .iter()
        .zip(&three.rows)
        .any(|(a, b)| a[1..4] != b[1..4]);
    assert!(differs, "--max 3 equals the first three columns of --max 5");
}

#[test]
fn formants_ceiling_step_and_window_set_the_grid() {
    let dir = TempDir::new("formants-grid");
    let wav = write_vowel(&dir, "a.wav", 0.5);
    for (step, ceiling, window) in [
        (0.01, 5000.0, 0.025),
        (0.02, 5500.0, 0.025),
        (0.01, 5500.0, 0.02),
    ] {
        let t = Table::parse(&ok(&[
            "formants",
            &wav,
            "--step",
            &step.to_string(),
            "--ceiling",
            &ceiling.to_string(),
            "--window",
            &window.to_string(),
            "--pre-emphasis",
            "0",
        ]));
        let grid = Grid::formant(8000, SR, step, ceiling, window);
        assert_eq!(t.rows.len(), grid.n, "{step} {ceiling} {window}");
        for k in 0..grid.n {
            assert_eq!(t.get(k, "time_s"), format!("{:.6}", grid.time(k)));
        }
        for row in &t.rows {
            assert!(row[1..].iter().all(|v| num(v) < ceiling - 50.0), "{row:?}");
        }
    }
}

#[test]
fn formants_praat_grid_places_the_frames_where_praat_does() {
    let dir = TempDir::new("formants-praat-grid");
    let wav = dir.file("a.wav");
    write_wav(&wav, SR, 1, &pcm(&sine(SR, 440, 0.5, 16013)));
    // Frames and first times measured in Praat 6.1.38 and 7.0.
    for (args, count, first, step) in [
        (["--step", "0"], 153, 0.02540625, 0.00625),
        (["--step", "0.01"], 96, 0.02540625, 0.01),
    ] {
        let mut a = vec!["formants", &wav, "--raw", "--praat-grid"];
        a.extend(args);
        let t = Table::parse(&ok(&a));
        assert_eq!(t.rows.len(), count, "{args:?}");
        for k in 0..count {
            assert_eq!(t.get(k, "time_s"), format!("{:.6}", first + k as f64 * step));
        }
    }
    let default = ok(&["formants", &wav]);
    assert_eq!(Table::parse(&default).get(0, "time_s"), "0.025000");
}

#[test]
fn a_zero_step_needs_the_praat_grid() {
    let dir = TempDir::new("formants-zero-step");
    let wav = write_vowel(&dir, "a.wav", 0.2);
    let rule = "error: --step must be between 0.001 and 0.1";
    assert_eq!(fails(&["formants", &wav, "--step", "0"]), rule);
    assert_eq!(fails(&["formants", &wav, "--praat-grid", "--step", "0.0005"]), rule);
    assert_eq!(fails(&["pitch", &wav, "--praat-grid"]), "error: unknown option --praat-grid");
}

#[test]
fn praat_grid_of_short_files_and_windows() {
    let dir = TempDir::new("formants-praat-short");
    let wav = write_vowel(&dir, "a.wav", 0.02);
    let short = Table::parse(&ok(&["formants", &wav, "--praat-grid"]));
    assert_eq!(short.rows.len(), 1);
    assert_eq!(short.get(0, "time_s"), format!("{:.6}", 0.01 + 0.5 / 11000.0));
    // 8 samples of window for 10 coefficients: no frames, as Praat refuses.
    let none = Table::parse(&ok(&["formants", &wav, "--praat-grid", "--window", "0.0004"]));
    assert!(none.rows.is_empty());
}

// spectrogram

/// Bins of an FFT over the next power of two above the physical window,
/// up to max_freq clamped to Nyquist.
fn spectrogram_bins(sr: u32, window: f64, max_freq: f64) -> (usize, f64) {
    let len = (2.0 * window * sr as f64).round() as usize;
    let fft = len.next_power_of_two();
    let df = sr as f64 / fft as f64;
    let max = max_freq.min(sr as f64 / 2.0);
    (((max / df).floor() as usize + 1).min(fft / 2 + 1), df)
}

#[test]
fn spectrogram_header_lists_bin_frequencies_up_to_max_freq() {
    let dir = TempDir::new("spectrogram-header");
    let wav = dir.file("tone.wav");
    let n = n_samples(0.5, SR);
    write_wav(&wav, SR, 1, &pcm(&sine(SR, 1000, 0.5, n)));
    for (args, max_freq) in [
        (vec![], 5000.0),
        (vec!["--max-freq", "2000"], 2000.0),
        (vec!["--max-freq", "20000"], 20000.0),
    ] {
        let mut a = vec!["spectrogram", wav.as_str()];
        a.extend(args);
        let t = Table::parse(&ok(&a));
        let (bins, df) = spectrogram_bins(SR, 0.005, max_freq);
        assert_eq!(t.header.len(), bins + 1, "max-freq {max_freq}");
        assert_eq!(t.header[0], "time_s");
        for (b, h) in t.header[1..].iter().enumerate() {
            assert_eq!(*h, format!("{:.1}", b as f64 * df));
        }
        let grid = Grid::spectrogram(n, SR, 0.002, 0.005);
        assert_eq!(t.rows.len(), grid.n);
        for k in [0, grid.n / 2, grid.n - 1] {
            assert_eq!(t.get(k, "time_s"), format!("{:.6}", grid.time(k)));
        }
    }
    // Clamped at Nyquist: 16000 / 256 Hz bins up to 8000 Hz.
    let t = Table::parse(&ok(&["spectrogram", &wav, "--max-freq", "20000"]));
    assert_eq!(t.header.last().unwrap(), "8000.0");
}

#[test]
fn spectrogram_peak_is_the_tone_bin_in_every_frame() {
    let dir = TempDir::new("spectrogram-peak");
    let wav = dir.file("tone.wav");
    write_wav(&wav, SR, 1, &pcm(&sine(SR, 1000, 0.5, 8000)));
    let t = Table::parse(&ok(&["spectrogram", &wav]));
    let tone = t.col("1000.0");
    for row in &t.rows {
        let v: Vec<f64> = row[1..].iter().map(|s| num(s)).collect();
        let peak = (0..v.len()).max_by(|&a, &b| v[a].total_cmp(&v[b])).unwrap();
        assert_eq!(peak + 1, tone, "time {}", row[0]);
    }
}

#[test]
fn spectrogram_window_and_step_set_bin_width_and_grid() {
    let dir = TempDir::new("spectrogram-grid");
    let wav = dir.file("tone.wav");
    let n = n_samples(0.5, SR);
    write_wav(&wav, SR, 1, &pcm(&sine(SR, 1000, 0.5, n)));
    let t = Table::parse(&ok(&[
        "spectrogram",
        &wav,
        "--window",
        "0.01",
        "--step",
        "0.004",
    ]));
    // 320-sample physical window, 512-point FFT: 31.25 Hz bins.
    let (bins, df) = spectrogram_bins(SR, 0.01, 5000.0);
    assert_eq!(df, 31.25);
    assert_eq!(t.header.len(), bins + 1);
    assert_eq!(t.header[2], format!("{:.1}", 31.25));
    let grid = Grid::spectrogram(n, SR, 0.004, 0.01);
    assert_eq!(t.rows.len(), grid.n);
    assert_eq!(t.get(0, "time_s"), format!("{:.6}", grid.time(0)));
}

#[test]
fn spectrogram_pre_emphasis_gain() {
    let dir = TempDir::new("spectrogram-preemph");
    let wav = dir.file("tone.wav");
    write_wav(&wav, SR, 1, &pcm(&sine(SR, 1000, 0.5, 8000)));
    let plain = Table::parse(&ok(&["spectrogram", &wav]));
    let emph = Table::parse(&ok(&["spectrogram", &wav, "--pre-emphasis", "50"]));
    // y[n] = x[n] - a x[n-1], a = exp(-2 pi 50 / fs), scales a steady tone by
    // |1 - a e^{-jw}|. The first frame holds the unfiltered first sample.
    let a = (-2.0 * PI * 50.0 / SR as f64).exp();
    let w = 2.0 * PI * 1000.0 / SR as f64;
    let gain_db = 10.0 * (1.0 - 2.0 * a * w.cos() + a * a).log10();
    let mid = plain.rows.len() / 2;
    let diff = emph.num(mid, "1000.0") - plain.num(mid, "1000.0");
    // Two values printed to 0.01 dB.
    assert_near(diff, gain_db, 0.011, "pre-emphasis gain");
}

// textgrid

fn summary_grid_tiers() -> Vec<Tier<'static>> {
    vec![
        Tier::Interval(
            "words",
            0.0,
            1.0,
            vec![
                (0.0, 0.3, "hola"),
                (0.3, 0.5, ""),
                (0.5, 1.0, "say \"hi\", ok"),
            ],
        ),
        Tier::Point("tones", 0.0, 1.0, vec![(0.25, "H*"), (0.75, "L%")]),
    ]
}

fn tier_lines(out: &str) -> Vec<String> {
    out.lines().skip(1).map(str::to_string).collect()
}

#[test]
fn textgrid_summary_lists_tiers_and_counts() {
    let dir = TempDir::new("textgrid-summary");
    let grid = dir.file("g.TextGrid");
    std::fs::write(&grid, textgrid_long(0.0, 1.0, &summary_grid_tiers())).unwrap();
    let out = ok(&["textgrid", &grid]);
    assert_eq!(
        out,
        format!(
            "{grid}: 0.000000 .. 1.000000 s, 2 tier(s)\n  \
             1: interval tier \"words\": 3 intervals (2 labelled)\n  \
             2: point tier \"tones\": 2 points\n"
        )
    );
}

#[test]
fn textgrid_reads_short_form_and_utf16() {
    let dir = TempDir::new("textgrid-forms");
    let long = dir.file("long.TextGrid");
    let short = dir.file("short.TextGrid");
    let utf16 = dir.file("utf16.TextGrid");
    std::fs::write(&long, textgrid_long(0.0, 1.0, &summary_grid_tiers())).unwrap();
    std::fs::write(&short, textgrid_short(0.0, 1.0, &summary_grid_tiers())).unwrap();
    std::fs::write(
        &utf16,
        utf16le_with_bom(&textgrid_long(0.0, 1.0, &summary_grid_tiers())),
    )
    .unwrap();
    let want = tier_lines(&ok(&["textgrid", &long]));
    assert_eq!(tier_lines(&ok(&["textgrid", &short])), want);
    assert_eq!(tier_lines(&ok(&["textgrid", &utf16])), want);
}

#[test]
fn textgrid_without_tiers_reports_zero_tiers() {
    let dir = TempDir::new("textgrid-empty");
    let grid = dir.file("g.TextGrid");
    std::fs::write(&grid, textgrid_long(0.0, 2.5, &[])).unwrap();
    assert_eq!(
        ok(&["textgrid", &grid]),
        format!("{grid}: 0.000000 .. 2.500000 s, 0 tier(s)\n")
    );
}

#[test]
fn textgrid_write_round_trips_in_utf8() {
    let dir = TempDir::new("textgrid-write");
    let src = dir.file("in.TextGrid");
    let dest = dir.file("out.TextGrid");
    let tiers = vec![
        Tier::Interval(
            "phones",
            0.0,
            1.0,
            vec![
                (0.0, 0.1, ""),
                (0.1, 1.0 / 3.0, "say \"hi\", ok"),
                (1.0 / 3.0, 0.6, "ñandú"),
                (0.6, 1.0, "two\nlines"),
            ],
        ),
        Tier::Point("marks", 0.0, 1.0, vec![(0.2, "p,1"), (0.7, "")]),
    ];
    std::fs::write(&src, textgrid_short(0.0, 1.0, &tiers)).unwrap();
    let out = ok(&["textgrid", &src, "--write", &dest]);
    assert!(
        out.ends_with(&format!("wrote long-form UTF-8 TextGrid to {dest}\n")),
        "{out}"
    );
    let bytes = std::fs::read(&dest).unwrap();
    assert!(
        bytes.starts_with(b"\xEF\xBB\xBFFile type = \"ooTextFile\"\nObject class = \"TextGrid\"\n")
    );
    let written = String::from_utf8(bytes[3..].to_vec()).unwrap();
    assert!(
        written.contains("text = \"say \"\"hi\"\", ok\""),
        "{written}"
    );
    assert!(written.contains("xmin = 0.1\n"), "{written}");
    assert_eq!(
        textgrid::parse_file(&dest).unwrap(),
        textgrid::parse_file(&src).unwrap()
    );
    let again = ok(&["textgrid", &dest]);
    assert_eq!(
        tier_lines(&again),
        tier_lines(&out)[..2].to_vec(),
        "summary of the written file"
    );
}

#[test]
fn textgrid_write_to_a_missing_directory_is_an_error() {
    let dir = TempDir::new("textgrid-write-fail");
    let src = dir.file("in.TextGrid");
    std::fs::write(&src, textgrid_long(0.0, 1.0, &summary_grid_tiers())).unwrap();
    let dest = dir.file("no/dir/out.TextGrid");
    let msg = fails(&["textgrid", &src, "--write", &dest]);
    assert!(msg.starts_with(&format!("error: {dest}: ")), "{msg}");
}

#[test]
fn malformed_textgrids_are_parse_errors_naming_the_file() {
    let dir = TempDir::new("textgrid-bad");
    let good = textgrid_long(0.0, 1.0, &summary_grid_tiers());
    let cases: [(&str, String); 6] = [
        (
            "not-oo",
            "File type = \"binary\"\nObject class = \"TextGrid\"\n".into(),
        ),
        (
            "not-grid",
            "File type = \"ooTextFile\"\nObject class = \"Pitch 1\"\n\nxmin = 0\n".into(),
        ),
        ("truncated", good[..good.len() / 2].to_string()),
        ("bad-class", good.replace("\"TextTier\"", "\"FancyTier\"")),
        ("bad-number", good.replace("xmax = 0.5 ", "xmax = half ")),
        (
            "unterminated",
            good.replace("text = \"hola\"", "text = \"hola"),
        ),
    ];
    for (name, body) in cases {
        let path = dir.file(&format!("{name}.TextGrid"));
        std::fs::write(&path, body).unwrap();
        let msg = fails(&["textgrid", &path]);
        assert!(
            msg.starts_with(&format!("error: {path}: TextGrid parse error: ")),
            "{name}: {msg}"
        );
    }
}

// measure: interval tiers

#[test]
fn measure_defaults_to_the_first_interval_tier() {
    let dir = TempDir::new("measure-default");
    let wav = take(&dir);
    let t = Table::parse(&ok(&["measure", &wav]));
    assert_eq!(t.header, INTERVAL_HEADER);
    assert_eq!(t.rows.len(), 2);
    let n = n_samples(0.7, SR);
    let f0 = Grid::pitch(n, SR, 0.01, 75.0);
    let int = Grid::intensity(n, SR, 0.01, 100.0);
    for (row, (label, a, b)) in [("a", 0.1, 0.25), (LABEL_B, 0.25, 0.4)].iter().enumerate() {
        assert_eq!(t.get(row, "tier"), "phones");
        assert_eq!(t.get(row, "label"), *label);
        assert_eq!(t.get(row, "tmin_s"), format!("{a:.6}"));
        assert_eq!(t.get(row, "tmax_s"), format!("{b:.6}"));
        assert_eq!(t.get(row, "duration_s"), format!("{:.6}", b - a));
        let frames = f0.count_in(*a, *b);
        assert_eq!(t.num(row, "f0_frames"), frames as f64);
        // A stationary tone is voiced throughout.
        assert_eq!(t.num(row, "voiced_f0_frames"), frames as f64);
        assert_eq!(t.num(row, "intensity_frames"), int.count_in(*a, *b) as f64);
        let tol = yin_tol(200.0, SR);
        assert_near(t.num(row, "mean_f0_hz"), 200.0, tol, "mean F0");
        assert_near(t.num(row, "median_f0_hz"), 200.0, tol, "median F0");
        assert_near(t.num(row, "mean_intensity_db"), sine_db(0.5), 0.002, "dB");
    }
}

#[test]
fn measure_all_includes_unlabelled_intervals() {
    let dir = TempDir::new("measure-all");
    let wav = take(&dir);
    let t = Table::parse(&ok(&["measure", &wav, "--all"]));
    let labels: Vec<&str> = t.rows.iter().map(|r| r[1].as_str()).collect();
    assert_eq!(labels, ["", "a", LABEL_B, ""]);
}

#[test]
fn measure_escapes_labels() {
    let dir = TempDir::new("measure-escape");
    let wav = take(&dir);
    let out = ok(&["measure", &wav]);
    assert!(out.contains(",\"b, \"\"q\"\"\nline2\","), "{out}");
    // The raw text has an extra line; the CSV still has 1 + 2 records.
    assert_eq!(out.lines().count(), 4);
    let t = Table::parse(&out);
    assert_eq!(t.rows.len(), 2);
    assert_eq!(t.get(1, "label"), LABEL_B);
}

#[test]
fn measure_named_interval_tier_and_explicit_textgrid() {
    let dir = TempDir::new("measure-tier");
    let wav = take(&dir);
    let other = dir.file("elsewhere.TextGrid");
    std::fs::rename(dir.file("take.TextGrid"), &other).unwrap();
    let t = Table::parse(&ok(&[
        "measure",
        &wav,
        "--textgrid",
        &other,
        "--tier",
        "words",
    ]));
    assert_eq!(t.rows.len(), 1);
    assert_eq!(t.get(0, "tier"), "words");
    assert_eq!(t.get(0, "label"), "word");
    assert_eq!(t.get(0, "duration_s"), "0.300000");
}

#[test]
fn measure_finds_a_lowercase_textgrid_sibling() {
    let dir = TempDir::new("measure-lowercase");
    let wav = take(&dir);
    std::fs::rename(dir.file("take.TextGrid"), dir.file("take.textgrid")).unwrap();
    assert_eq!(Table::parse(&ok(&["measure", &wav])).rows.len(), 2);
}

#[test]
fn measure_mid50_aggregates_over_the_middle_half_only() {
    let dir = TempDir::new("measure-mid50");
    let wav = dir.file("steps.wav");
    // The middle half of [0.1, 0.5] is the 200 Hz piece.
    let s = pieces(SR, &[(0.2, 300, 0.5), (0.2, 200, 0.5), (0.2, 300, 0.5)]);
    write_wav(&wav, SR, 1, &pcm(&s));
    std::fs::write(
        dir.file("steps.TextGrid"),
        textgrid_long(
            0.0,
            0.6,
            &[Tier::Interval(
                "v",
                0.0,
                0.6,
                vec![(0.0, 0.1, ""), (0.1, 0.5, "v"), (0.5, 0.6, "")],
            )],
        ),
    )
    .unwrap();
    let whole = Table::parse(&ok(&["measure", &wav]));
    let mid = Table::parse(&ok(&["measure", &wav, "--mid50"]));
    let f0 = Grid::pitch(s.len(), SR, 0.01, 75.0);
    let int = Grid::intensity(s.len(), SR, 0.01, 100.0);
    assert_eq!(whole.num(0, "f0_frames"), f0.count_in(0.1, 0.5) as f64);
    assert_eq!(mid.num(0, "f0_frames"), f0.count_in(0.2, 0.4) as f64);
    assert_eq!(
        mid.num(0, "intensity_frames"),
        int.count_in(0.2, 0.4) as f64
    );
    // A few frames at the edges of the 200 Hz piece straddle the change.
    assert_near(
        mid.num(0, "median_f0_hz"),
        200.0,
        yin_tol(200.0, SR),
        "mid50 median",
    );
    // Duration and the formant midpoint ignore --mid50.
    for c in [
        "tmin_s",
        "tmax_s",
        "duration_s",
        "f1_mid_hz",
        "f2_mid_hz",
        "f3_mid_hz",
    ] {
        assert_eq!(whole.get(0, c), mid.get(0, c), "{c}");
    }
}

#[test]
fn measure_contour_samples_three_points() {
    let dir = TempDir::new("measure-contour");
    let wav = dir.file("rise.wav");
    // 200 Hz then 300 Hz; over [0.1, 0.5] the 20% and 80% points (0.18 and
    // 0.42 s) lie 0.12 s from the change.
    let s = pieces(SR, &[(0.3, 200, 0.5), (0.3, 300, 0.5)]);
    write_wav(&wav, SR, 1, &pcm(&s));
    std::fs::write(
        dir.file("rise.TextGrid"),
        textgrid_long(
            0.0,
            0.6,
            &[Tier::Interval(
                "v",
                0.0,
                0.6,
                vec![(0.0, 0.1, ""), (0.1, 0.5, "v"), (0.5, 0.6, "")],
            )],
        ),
    )
    .unwrap();
    let t = Table::parse(&ok(&["measure", &wav, "--contour"]));
    let mut want: Vec<&str> = INTERVAL_HEADER.to_vec();
    want.extend([
        "f0_20_hz",
        "f0_50_hz",
        "f0_80_hz",
        "int_20_db",
        "int_50_db",
        "int_80_db",
    ]);
    assert_eq!(t.header, want);
    assert_near(t.num(0, "f0_20_hz"), 200.0, yin_tol(200.0, SR), "f0 at 20%");
    assert_near(t.num(0, "f0_80_hz"), 300.0, yin_tol(300.0, SR), "f0 at 80%");
    // The 50% frame spans the frequency change; 20% and 80% do not.
    for c in ["int_20_db", "int_80_db"] {
        assert_near(t.num(0, c), sine_db(0.5), 0.002, c);
    }
    t.num(0, "int_50_db");
}

#[test]
fn measure_moments_of_two_equal_tones_are_analytic() {
    let dir = TempDir::new("measure-moments");
    let wav = dir.file("two.wav");
    // At 8192 Hz the middle half of [0.125, 0.375] is 1024 samples, with 1000
    // and 2000 Hz on bins 125 and 250. Two equal lines: CoG midway, SD half
    // their distance, skewness 0, excess kurtosis 1 - 3.
    let sr = 8192;
    let n = n_samples(0.5, sr);
    let s: Vec<f64> = sine(sr, 1000, 0.4, n)
        .iter()
        .zip(sine(sr, 2000, 0.4, n))
        .map(|(a, b)| a + b)
        .collect();
    write_wav(&wav, sr, 1, &pcm(&s));
    std::fs::write(
        dir.file("two.TextGrid"),
        textgrid_long(
            0.0,
            0.5,
            &[Tier::Interval(
                "s",
                0.0,
                0.5,
                vec![
                    (0.0, 0.125, ""),
                    (0.125, 0.375, "s"),
                    (0.375, 0.3755, "t"),
                    (0.3755, 0.5, ""),
                ],
            )],
        ),
    )
    .unwrap();
    let t = Table::parse(&ok(&["measure", &wav, "--moments"]));
    let mut want: Vec<&str> = INTERVAL_HEADER.to_vec();
    want.extend(["cog_hz", "spec_sd_hz", "skewness", "kurtosis"]);
    assert_eq!(t.header, want);
    // 16-bit rounding changes the power ratio of the lines by up to 2e-4: CoG
    // by 0.05 Hz and skewness by 2e-4.
    assert_near(t.num(0, "cog_hz"), 1500.0, 0.05, "CoG");
    assert_near(t.num(0, "spec_sd_hz"), 500.0, 0.001, "SD");
    assert_near(t.num(0, "skewness"), 0.0, 3e-4, "skewness");
    assert_near(t.num(0, "kurtosis"), -2.0, 1e-4, "kurtosis");
    // "t" lasts 0.5 ms: its middle half is 2 samples, too short for a spectrum.
    assert_eq!(t.get(1, "label"), "t");
    for c in ["cog_hz", "spec_sd_hz", "skewness", "kurtosis"] {
        assert_eq!(t.get(1, c), "", "{c}");
    }
}

#[test]
fn measure_join_adds_the_label_containing_each_midpoint() {
    let dir = TempDir::new("measure-join");
    let wav = take(&dir);
    let t = Table::parse(&ok(&["measure", &wav, "--join", "words", "--all"]));
    assert_eq!(t.header.last().unwrap(), "join_label");
    assert_eq!(t.header.len(), INTERVAL_HEADER.len() + 1);
    let joined: Vec<(&str, &str)> = t
        .rows
        .iter()
        .map(|r| (r[1].as_str(), r[r.len() - 1].as_str()))
        .collect();
    assert_eq!(
        joined,
        [("", ""), ("a", "word"), (LABEL_B, "word"), ("", "")]
    );
}

#[test]
fn measure_missing_values_are_blank() {
    let dir = TempDir::new("measure-missing");
    let wav = dir.file("silence.wav");
    write_wav(&wav, SR, 1, &vec![0; 8000]);
    std::fs::write(dir.file("silence.TextGrid"), one_interval_grid(0.5, "sil")).unwrap();
    let t = Table::parse(&ok(&["measure", &wav, "--contour", "--moments"]));
    for c in [
        "mean_f0_hz",
        "median_f0_hz",
        "f1_mid_hz",
        "f2_mid_hz",
        "f3_mid_hz",
        "f0_20_hz",
        "f0_50_hz",
        "f0_80_hz",
        "cog_hz",
        "spec_sd_hz",
        "skewness",
        "kurtosis",
    ] {
        assert_eq!(t.get(0, c), "", "{c}");
    }
    assert_eq!(
        t.num(0, "f0_frames"),
        Grid::pitch(8000, SR, 0.01, 75.0).n as f64
    );
    assert_eq!(t.get(0, "voiced_f0_frames"), "0");
    // Digital silence has no mean level; a single frame reads -300 dB.
    assert_eq!(t.get(0, "mean_intensity_db"), "");
    assert_eq!(t.get(0, "intensity_frames"), "0");
    assert_eq!(t.get(0, "int_50_db"), "-300.000");
    let pitch = Table::parse(&ok(&["pitch", &wav]));
    assert!(pitch.rows.iter().all(|r| r[1] == "0.000"));
    let formants = Table::parse(&ok(&["formants", &wav]));
    assert!(formants.rows.iter().all(|r| r[1] == "0.000"));
}

#[test]
fn measure_midpoint_formants_stay_inside_the_interval() {
    let dir = TempDir::new("measure-formant-mid");
    let wav = write_vowel(&dir, "a.wav", 0.5);
    std::fs::write(
        dir.file("a.TextGrid"),
        textgrid_long(
            0.0,
            0.5,
            &[Tier::Interval(
                "v",
                0.0,
                0.5,
                vec![
                    (0.0, 0.02, "early"),
                    (0.02, 0.2, ""),
                    (0.2, 0.3, "v"),
                    (0.3, 0.5, ""),
                ],
            )],
        ),
    )
    .unwrap();
    let t = Table::parse(&ok(&["measure", &wav, "--bandwidth-filter"]));
    // The first formant frame is centred at 0.025 s, after "early" ends.
    let grid = Grid::formant(8000, SR, 0.01, 5500.0, 0.025);
    assert!(grid.time(0) > 0.02);
    assert_eq!(t.get(0, "label"), "early");
    for c in ["f1_mid_hz", "f2_mid_hz", "f3_mid_hz"] {
        assert_eq!(t.get(0, c), "", "{c}");
    }
    let tol = VOWEL_F0 as f64 / 2.0;
    assert_eq!(t.get(1, "label"), "v");
    for (i, &(f, _)) in VOWEL_A.iter().enumerate() {
        assert_near(
            t.num(1, &format!("f{}_mid_hz", i + 1)),
            f,
            tol,
            "midpoint formant",
        );
    }
}

// measure: point tiers

#[test]
fn measure_point_tier_lists_marked_points() {
    let dir = TempDir::new("measure-points");
    let wav = take(&dir);
    let t = Table::parse(&ok(&["measure", &wav, "--tier", "bursts"]));
    assert_eq!(t.header, POINT_HEADER);
    let marks: Vec<&str> = t.rows.iter().map(|r| r[1].as_str()).collect();
    assert_eq!(marks, ["x", "y", "end", "z"]);
    assert_eq!(t.get(0, "time_s"), "0.150000");
    for row in 0..t.rows.len() {
        assert_eq!(t.get(row, "tier"), "bursts");
        assert_near(t.num(row, "f0_hz"), 200.0, yin_tol(200.0, SR), "f0");
        assert_near(t.num(row, "intensity_db"), sine_db(0.5), 0.002, "dB");
    }
    let all = Table::parse(&ok(&["measure", &wav, "--tier", "bursts", "--all"]));
    assert_eq!(all.rows.len(), 5);
    assert_eq!(all.get(1, "label"), "");
}

/// The value of `column` in the frame of `csv` nearest `t`.
fn frame_near(csv: &str, t: f64, column: usize) -> f64 {
    csv.lines()
        .skip(1)
        .map(|l| {
            l.split(',')
                .map(|v| v.parse().unwrap())
                .collect::<Vec<f64>>()
        })
        .min_by(|a, b| (a[0] - t).abs().total_cmp(&(b[0] - t).abs()))
        .unwrap()[column]
}

#[test]
fn measure_step_sets_the_grid_of_every_track() {
    let dir = TempDir::new("measure-step");
    let wav = write_vowel(&dir, "a.wav", 0.5);
    std::fs::write(dir.file("a.TextGrid"), one_interval_grid(0.5, "v")).unwrap();
    let t = Table::parse(&ok(&["measure", &wav, "--step", "0.004"]));
    let n = n_samples(0.5, SR);
    assert_eq!(
        t.num(0, "f0_frames"),
        Grid::pitch(n, SR, 0.004, 75.0).n as f64
    );
    assert_eq!(
        t.num(0, "intensity_frames"),
        Grid::intensity(n, SR, 0.004, 100.0).n as f64
    );
    let formants = ok(&["formants", &wav, "--step", "0.004"]);
    assert_eq!(t.num(0, "f1_mid_hz"), frame_near(&formants, 0.25, 1));
}

#[test]
fn measure_takes_the_formant_settings_of_the_app() {
    let dir = TempDir::new("measure-formants");
    let wav = write_vowel(&dir, "a.wav", 0.5);
    std::fs::write(dir.file("a.TextGrid"), one_interval_grid(0.5, "v")).unwrap();
    let set = [
        "measure",
        &wav,
        "--formant-ceiling",
        "5000",
        "--max-formants",
        "4",
    ];
    let t = Table::parse(&ok(&set));
    let formants = ok(&["formants", &wav, "--ceiling", "5000", "--max", "4"]);
    for (k, c) in ["f1_mid_hz", "f2_mid_hz", "f3_mid_hz"].iter().enumerate() {
        assert_eq!(t.num(0, c), frame_near(&formants, 0.25, k + 1), "{c}");
    }
    let default = Table::parse(&ok(&["measure", &wav]));
    assert_ne!(default.num(0, "f3_mid_hz"), t.num(0, "f3_mid_hz"));
    for (option, value, message) in [
        ("--formant-ceiling", "2999", "between 3000 and 11000"),
        ("--max-formants", "7", "between 3 and 6"),
    ] {
        let msg = fails(&["measure", &wav, option, value]);
        assert!(msg.contains(option) && msg.contains(message), "{msg}");
    }
}

#[test]
fn measure_takes_the_intensity_minimum_pitch_of_the_app() {
    let dir = TempDir::new("measure-min-pitch");
    let wav = write_vowel(&dir, "a.wav", 0.5);
    std::fs::write(dir.file("a.TextGrid"), one_interval_grid(0.5, "v")).unwrap();
    let t = Table::parse(&ok(&["measure", &wav, "--min-pitch", "50"]));
    assert_eq!(
        t.num(0, "intensity_frames"),
        Grid::intensity(n_samples(0.5, SR), SR, 0.01, 50.0).n as f64
    );
    let msg = fails(&["measure", &wav, "--min-pitch", "29"]);
    assert!(
        msg.contains("--min-pitch must be between 30 and 600"),
        "{msg}"
    );
}

#[test]
fn measure_leaves_times_outside_the_audio_blank() {
    let dir = TempDir::new("measure-outside");
    let wav = write_vowel(&dir, "a.wav", 0.5);
    let grid = |tiers: &[Tier]| {
        std::fs::write(dir.file("a.TextGrid"), textgrid_long(0.0, 8.0, tiers)).unwrap();
    };
    let points = vec![(0.25, "in"), (0.5, "end"), (0.501, "past"), (7.5, "far")];
    grid(&[Tier::Point("pts", 0.0, 8.0, points)]);
    let t = Table::parse(&ok(&["measure", &wav, "--tier", "pts"]));
    for c in ["f0_hz", "intensity_db", "f1_hz", "f2_hz", "f3_hz"] {
        assert!(t.num(0, c) > 0.0 && t.num(1, c) > 0.0, "{c}");
        assert_eq!((t.get(2, c), t.get(3, c)), ("", ""), "{c}");
    }
    // The midpoint and the 80% point of the interval lie past the audio.
    grid(&[Tier::Interval("p", 0.0, 8.0, vec![(0.2, 1.2, "v")])]);
    let t = Table::parse(&ok(&["measure", &wav, "--contour"]));
    for c in ["mean_f0_hz", "mean_intensity_db", "f0_20_hz", "int_20_db"] {
        assert!(t.num(0, c) > 0.0, "{c}");
    }
    for c in [
        "f1_mid_hz",
        "f2_mid_hz",
        "f3_mid_hz",
        "f0_50_hz",
        "f0_80_hz",
        "int_50_db",
        "int_80_db",
    ] {
        assert_eq!(t.get(0, c), "", "{c}");
    }
}

#[test]
fn measure_rel_tier_adds_containing_label_and_boundary_distances() {
    let dir = TempDir::new("measure-rel");
    let wav = take(&dir);
    let t = Table::parse(&ok(&[
        "measure",
        &wav,
        "--tier",
        "bursts",
        "--rel-tier",
        "phones",
    ]));
    let mut want: Vec<&str> = POINT_HEADER.to_vec();
    want.extend(["rel_label", "to_start_s", "to_end_s"]);
    assert_eq!(t.header, want);
    let rel: Vec<[&str; 3]> = t
        .rows
        .iter()
        .map(|r| [r[8].as_str(), r[9].as_str(), r[10].as_str()])
        .collect();
    assert_eq!(
        rel,
        [
            ["a", "0.050000", "0.100000"],
            ["", "0.100000", "0.100000"],
            // The tier's end time belongs to its last interval.
            ["", "0.200000", "0.000000"],
            // 0.65 s is past the phones tier: no interval, blank distances.
            ["", "", ""],
        ]
    );
}

#[test]
fn measure_tier_lookup_errors_name_the_tier() {
    let dir = TempDir::new("measure-tier-errors");
    let wav = take(&dir);
    let grid = dir.file("take.TextGrid");
    assert_eq!(
        fails(&["measure", &wav, "--tier", "nope"]),
        format!("error: no tier named \"nope\" in {grid}")
    );
    assert_eq!(
        fails(&["measure", &wav, "--join", "nope"]),
        "error: no interval tier named \"nope\" (--join)"
    );
    assert_eq!(
        fails(&["measure", &wav, "--join", "bursts"]),
        "error: no interval tier named \"bursts\" (--join)"
    );
    assert_eq!(
        fails(&["measure", &wav, "--tier", "bursts", "--rel-tier", "nope"]),
        "error: no interval tier named \"nope\" (--rel-tier)"
    );
    std::fs::write(
        &grid,
        textgrid_long(0.0, 0.7, &[Tier::Point("p", 0.0, 0.7, vec![(0.1, "x")])]),
    )
    .unwrap();
    assert_eq!(
        fails(&["measure", &wav]),
        format!("error: {grid} has no interval tier")
    );
}

#[test]
fn measure_without_a_sibling_textgrid_asks_for_one() {
    let dir = TempDir::new("measure-no-grid");
    let wav = dir.file("lonely.wav");
    write_wav(&wav, SR, 1, &pcm(&sine(SR, 200, 0.5, 4000)));
    assert_eq!(
        fails(&["measure", &wav]),
        format!("error: no sibling TextGrid for {wav}; pass --textgrid FILE")
    );
}

#[test]
fn measure_reports_malformed_textgrid_and_wav() {
    let dir = TempDir::new("measure-bad-inputs");
    let wav = take(&dir);
    let grid = dir.file("take.TextGrid");
    std::fs::write(
        &grid,
        "File type = \"ooTextFile\"\nObject class = \"TextGrid\"\n\nxmin = 0\n",
    )
    .unwrap();
    let msg = fails(&["measure", &wav]);
    assert!(
        msg.starts_with(&format!("error: {grid}: TextGrid parse error")),
        "{msg}"
    );
    std::fs::write(&grid, textgrid_long(0.0, 0.7, &take_tiers())).unwrap();
    std::fs::write(&wav, b"RIFF\x04\0\0\0WAVE").unwrap();
    let msg = fails(&["measure", &wav]);
    assert!(msg.starts_with(&format!("error: {wav}: ")), "{msg}");
    let missing = dir.file("missing.wav");
    let msg = fails(&["measure", &missing, "--textgrid", &grid]);
    assert!(msg.starts_with(&format!("error: {missing}: ")), "{msg}");
}

// measure: manual pitch corrections

/// Sets every frame of [0.1, 0.25) ("a") to 300 Hz and one frame of
/// [0.25, 0.4) to unvoiced, at the default settings.
fn write_take_edits(dir: &TempDir) -> (Vec<usize>, usize) {
    let grid = Grid::pitch(n_samples(0.7, SR), SR, 0.01, 75.0);
    let in_a: Vec<usize> = (0..grid.n)
        .filter(|&k| grid.time(k) >= 0.1 && grid.time(k) < 0.25)
        .collect();
    let unvoiced = grid.nearest(0.3);
    let mut csv = EDITS_HEADER.to_string();
    for &k in &in_a {
        csv += &format!("{:.6},300.000\n", grid.time(k));
    }
    csv += &format!("{:.6},0.000\n", grid.time(unvoiced));
    std::fs::write(dir.file("take.pitchedits.csv"), csv).unwrap();
    (in_a, unvoiced)
}

#[test]
fn measure_applies_sibling_pitch_edits_and_counts_edited_frames() {
    let dir = TempDir::new("measure-edits");
    let wav = take(&dir);
    let (in_a, _) = write_take_edits(&dir);
    let t = Table::parse(&ok(&["measure", &wav]));
    assert_eq!(t.header.last().unwrap(), "f0_edited_frames");
    assert_eq!(t.header.len(), INTERVAL_HEADER.len() + 1);
    assert_eq!(t.get(0, "mean_f0_hz"), "300.000");
    assert_eq!(t.get(0, "median_f0_hz"), "300.000");
    assert_eq!(t.num(0, "f0_edited_frames"), in_a.len() as f64);
    assert_eq!(t.num(0, "voiced_f0_frames"), in_a.len() as f64);
    assert_eq!(t.get(1, "f0_edited_frames"), "1");
    assert_eq!(t.num(1, "voiced_f0_frames"), t.num(1, "f0_frames") - 1.0);
    assert_near(
        t.num(1, "mean_f0_hz"),
        200.0,
        yin_tol(200.0, SR),
        "unedited F0",
    );
}

#[test]
fn measure_point_rows_flag_points_on_edited_frames() {
    let dir = TempDir::new("measure-edits-points");
    let wav = take(&dir);
    write_take_edits(&dir);
    let t = Table::parse(&ok(&["measure", &wav, "--tier", "bursts"]));
    assert_eq!(t.header.last().unwrap(), "f0_edited");
    // 0.15 s falls on an edited frame of "a"; 0.5 s does not.
    assert_eq!(t.get(0, "f0_hz"), "300.000");
    assert_eq!(t.get(0, "f0_edited"), "1");
    assert_eq!(t.get(1, "f0_edited"), "0");
}

#[test]
fn measure_rejects_pitch_edits_made_at_other_settings() {
    let dir = TempDir::new("measure-edits-mismatch");
    let wav = take(&dir);
    write_take_edits(&dir);
    let edits = dir.file("take.pitchedits.csv");
    for (flag, value) in [
        ("--step", "0.005"),
        ("--floor", "100"),
        ("--ceiling", "500"),
    ] {
        let msg = fails(&["measure", &wav, flag, value]);
        assert!(msg.contains(&edits), "{msg}");
        assert!(msg.contains("--ignore-pitch-edits"), "{msg}");
    }
    let msg = fails(&["voice", &wav, "--ceiling", "500"]);
    assert!(msg.contains("--ignore-pitch-edits"), "{msg}");
}

#[test]
fn measure_ignore_pitch_edits_measures_the_automatic_track() {
    let dir = TempDir::new("measure-edits-ignored");
    let wav = take(&dir);
    write_take_edits(&dir);
    for extra in [vec![], vec!["--ceiling", "500"]] {
        let mut a = vec!["measure", wav.as_str(), "--ignore-pitch-edits"];
        a.extend(extra);
        let t = Table::parse(&ok(&a));
        assert_eq!(t.header, INTERVAL_HEADER);
        assert_near(t.num(0, "mean_f0_hz"), 200.0, yin_tol(200.0, SR), "F0");
    }
}

#[test]
fn measure_reports_a_malformed_pitch_edits_file() {
    let dir = TempDir::new("measure-edits-bad");
    let wav = take(&dir);
    let edits = dir.file("take.pitchedits.csv");
    std::fs::write(&edits, "time_s,f0_hz\n0.1,200\n").unwrap();
    let msg = fails(&["measure", &wav]);
    assert!(msg.starts_with(&format!("error: {edits}: ")), "{msg}");
    std::fs::write(&edits, format!("{EDITS_HEADER}0.1,-5\n")).unwrap();
    assert!(fails(&["measure", &wav]).contains("out of range"));
}

// voice

fn voice_rows(out: &str) -> Vec<(String, String)> {
    let t = Table::parse(out);
    assert_eq!(t.header, ["metric", "value"]);
    t.rows
        .into_iter()
        .map(|r| (r[0].clone(), r[1].clone()))
        .collect()
}

const VOICE_METRICS: [&str; 7] = [
    "mean_hnr_db",
    "jitter_local",
    "shimmer_local",
    "n_periods",
    "median_f0_hz",
    "mean_f0_hz",
    "sd_f0_hz",
];

#[test]
fn voice_report_of_a_pure_tone() {
    let dir = TempDir::new("voice");
    let wav = dir.file("tone.wav");
    write_wav(&wav, SR, 1, &pcm(&sine(SR, 200, 0.5, 8000)));
    let rows = voice_rows(&ok(&["voice", &wav]));
    let names: Vec<&str> = rows.iter().map(|r| r.0.as_str()).collect();
    assert_eq!(names, VOICE_METRICS);
    let v = |name: &str| num(&rows.iter().find(|r| r.0 == name).unwrap().1);
    // The 16-bit signal repeats every 80 samples.
    assert_eq!(v("jitter_local"), 0.0);
    assert_eq!(v("shimmer_local"), 0.0);
    let tol = yin_tol(200.0, SR);
    assert_near(v("median_f0_hz"), 200.0, tol, "median");
    assert_near(v("mean_f0_hz"), 200.0, tol, "mean");
    assert!(v("sd_f0_hz") < tol);
    // HNR is capped at 60 dB.
    let hnr = v("mean_hnr_db");
    assert!(hnr > 0.0 && hnr <= 60.0, "{hnr}");
}

#[test]
#[ignore = "known limitation: waveform matching finds no pulse within half a period of either end of the signal, so the 0.5 s tone reads 98 of its 99 periods (Praat 96); edge pulses that find it were not adopted (docs/VALIDATION.md)"]
fn voice_report_counts_every_period_of_a_pure_tone() {
    let dir = TempDir::new("voice-periods");
    let wav = dir.file("tone.wav");
    write_wav(&wav, SR, 1, &pcm(&sine(SR, 200, 0.5, 8000)));
    let rows = voice_rows(&ok(&["voice", &wav]));
    let v = |name: &str| num(&rows.iter().find(|r| r.0 == name).unwrap().1);
    // Positive peaks at samples 20 + 80 m below 8000: 100 pulses, 99 periods.
    assert_eq!(v("n_periods"), 99.0);
}

#[test]
fn voice_report_of_silence_is_nan_with_no_periods() {
    let dir = TempDir::new("voice-silence");
    let wav = dir.file("silence.wav");
    write_wav(&wav, SR, 1, &vec![0; 8000]);
    let rows = voice_rows(&ok(&["voice", &wav]));
    for (name, value) in rows {
        let want = if name == "n_periods" { "0" } else { "nan" };
        assert_eq!(value, want, "{name}");
    }
}

#[test]
fn voice_report_counts_edited_frames() {
    let dir = TempDir::new("voice-edits");
    let wav = take(&dir);
    let (in_a, _) = write_take_edits(&dir);
    let rows = voice_rows(&ok(&["voice", &wav]));
    assert_eq!(rows.len(), VOICE_METRICS.len() + 1);
    assert_eq!(
        rows.last().unwrap(),
        &("f0_edited_frames".to_string(), (in_a.len() + 1).to_string())
    );
    let plain = voice_rows(&ok(&["voice", &wav, "--ignore-pitch-edits"]));
    assert_eq!(plain.len(), VOICE_METRICS.len());
}

// measure: directory batch

fn annotated(dir: &TempDir, stem: &str, freq: u32) {
    let wav = dir.file(&format!("{stem}.wav"));
    write_wav(&wav, SR, 1, &pcm(&sine(SR, freq, 0.5, n_samples(0.7, SR))));
    std::fs::write(
        dir.file(&format!("{stem}.TextGrid")),
        textgrid_long(0.0, 0.7, &take_tiers()),
    )
    .unwrap();
}

#[test]
fn measure_directory_adds_a_file_column_in_sorted_order() {
    let dir = TempDir::new("batch");
    annotated(&dir, "b", 300);
    annotated(&dir, "a", 200);
    write_wav(&dir.file("c.wav"), SR, 1, &pcm(&sine(SR, 200, 0.5, 4000)));
    std::fs::write(dir.file("notes.txt"), "not audio").unwrap();
    let out = openphon(&["measure", &dir.dir(), "--tier", "phones"]);
    assert!(out.status.success());
    // c.wav has no TextGrid: skipped without a message.
    assert_eq!(text(&out.stderr), "measured 2 file(s)\n");
    let t = Table::parse(&text(&out.stdout));
    let mut want = vec!["file"];
    want.extend(INTERVAL_HEADER);
    assert_eq!(t.header, want);
    let files: Vec<&str> = t.rows.iter().map(|r| r[0].as_str()).collect();
    assert_eq!(files, ["a.wav", "a.wav", "b.wav", "b.wav"]);
    assert_near(
        t.num(0, "mean_f0_hz"),
        200.0,
        yin_tol(200.0, SR),
        "a.wav F0",
    );
    assert_near(
        t.num(2, "mean_f0_hz"),
        300.0,
        yin_tol(300.0, SR),
        "b.wav F0",
    );
    assert_eq!(t.get(1, "label"), LABEL_B);
}

#[test]
fn measure_directory_skips_failing_files_and_reports_them() {
    let dir = TempDir::new("batch-failing");
    annotated(&dir, "good", 200);
    std::fs::write(dir.file("bad.wav"), b"not a wav at all").unwrap();
    std::fs::write(
        dir.file("bad.TextGrid"),
        textgrid_long(0.0, 0.7, &take_tiers()),
    )
    .unwrap();
    let out = openphon(&["measure", &dir.dir()]);
    assert_eq!(out.status.code(), Some(2));
    let err = text(&out.stderr);
    assert!(err.contains("skipping bad.wav: "), "{err}");
    assert!(err.contains("not a RIFF/WAVE file"), "{err}");
    assert!(
        err.ends_with("measured 1 file(s)\nskipped 1 file(s): bad.wav\n"),
        "{err}"
    );
    let t = Table::parse(&text(&out.stdout));
    assert!(t.rows.iter().all(|r| r[0] == "good.wav"));
    assert_eq!(t.rows.len(), 2);
}

#[test]
fn measure_directory_skips_files_whose_tier_kind_differs() {
    let dir = TempDir::new("batch-kinds");
    for (stem, tier) in [
        (
            "a",
            Tier::Interval("marks", 0.0, 0.5, vec![(0.0, 0.5, "v")]),
        ),
        ("b", Tier::Point("marks", 0.0, 0.5, vec![(0.25, "p")])),
    ] {
        write_wav(
            &dir.file(&format!("{stem}.wav")),
            SR,
            1,
            &pcm(&sine(SR, 200, 0.5, 8000)),
        );
        std::fs::write(
            dir.file(&format!("{stem}.TextGrid")),
            textgrid_long(0.0, 0.5, &[tier]),
        )
        .unwrap();
    }
    let out = openphon(&["measure", &dir.dir(), "--tier", "marks"]);
    assert_eq!(out.status.code(), Some(2));
    let err = text(&out.stderr);
    assert!(
        err.contains("skipping b.wav: its tier kind produces different columns than earlier files"),
        "{err}"
    );
    let t = Table::parse(&text(&out.stdout));
    assert_eq!(t.rows.len(), 1);
    assert_eq!(t.get(0, "file"), "a.wav");
}

#[test]
fn measure_directory_without_measurable_files() {
    let dir = TempDir::new("batch-all-failing");
    for stem in ["a", "b"] {
        annotated(&dir, stem, 200);
        std::fs::write(dir.file(&format!("{stem}.wav")), b"not a wav at all").unwrap();
    }
    let out = openphon(&["measure", &dir.dir()]);
    assert_eq!(out.status.code(), Some(1));
    assert!(out.stdout.is_empty());
    let err = text(&out.stderr);
    assert!(
        err.contains("error: none of the 2 annotated file(s) could be measured: a.wav, b.wav\n"),
        "{err}"
    );
}

#[test]
fn measure_directory_rejects_textgrid_option_and_empty_directories() {
    let dir = TempDir::new("batch-errors");
    assert_eq!(
        fails(&["measure", &dir.dir()]),
        "error: no WAV with a sibling TextGrid found in the directory"
    );
    annotated(&dir, "a", 200);
    assert_eq!(
        fails(&["measure", &dir.dir(), "--textgrid", &dir.file("a.TextGrid")]),
        "error: --textgrid cannot be combined with a directory input"
    );
}

#[test]
fn measure_directory_edit_column_defaults_to_zero() {
    let dir = TempDir::new("batch-edits");
    annotated(&dir, "take", 200);
    annotated(&dir, "zplain", 200);
    let (in_a, _) = write_take_edits(&dir);
    let out = openphon(&["measure", &dir.dir()]);
    assert!(out.status.success());
    let t = Table::parse(&text(&out.stdout));
    assert_eq!(t.header.last().unwrap(), "f0_edited_frames");
    let edited: Vec<(&str, &str)> = t
        .rows
        .iter()
        .map(|r| (r[0].as_str(), r[r.len() - 1].as_str()))
        .collect();
    let n_a = in_a.len().to_string();
    assert_eq!(
        edited,
        [
            ("take.wav", n_a.as_str()),
            ("take.wav", "1"),
            ("zplain.wav", "0"),
            ("zplain.wav", "0"),
        ]
    );
}

#[test]
fn measure_directory_accepts_uppercase_wav_extension() {
    let dir = TempDir::new("batch-upper");
    write_wav(
        &dir.file("LOUD.WAV"),
        SR,
        1,
        &pcm(&sine(SR, 200, 0.5, 8000)),
    );
    std::fs::write(dir.file("LOUD.TextGrid"), one_interval_grid(0.5, "a")).unwrap();
    let t = Table::parse(&ok(&["measure", &dir.dir()]));
    assert_eq!(t.rows.len(), 1);
    assert_eq!(t.get(0, "file"), "LOUD.WAV");
}

#[test]
fn measure_directory_measures_mixed_case_wav_extension() {
    let dir = TempDir::new("batch-mixed-case");
    write_wav(
        &dir.file("Take.Wav"),
        SR,
        1,
        &pcm(&sine(SR, 200, 0.5, 8000)),
    );
    std::fs::write(dir.file("Take.TextGrid"), one_interval_grid(0.5, "a")).unwrap();
    let t = Table::parse(&ok(&["measure", &dir.dir()]));
    assert_eq!(t.rows.len(), 1);
    assert_eq!(t.get(0, "file"), "Take.Wav");
}
