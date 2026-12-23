//! Tests of the bridge functions in `api::core`: array layouts, agreement
//! between the free functions and the `Sound` handle, range clamping, file
//! round trips and error paths.

use crate::api::core::*;
use std::f64::consts::PI;
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};

const SR: u32 = 16000;

struct TempDir(PathBuf);

impl TempDir {
    fn new(tag: &str) -> TempDir {
        static COUNTER: AtomicUsize = AtomicUsize::new(0);
        let n = COUNTER.fetch_add(1, Ordering::SeqCst);
        let dir = std::env::temp_dir().join(format!(
            "openphon-bridge-test-{}-{tag}-{n}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        TempDir(dir)
    }

    fn file(&self, name: &str) -> String {
        self.0.join(name).to_string_lossy().into_owned()
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn wav_bytes(format_tag: u16, rate: u32, channels: u16, bits: u16, data: &[u8]) -> Vec<u8> {
    let block = channels * bits / 8;
    let mut b = Vec::new();
    b.extend_from_slice(b"RIFF");
    b.extend_from_slice(&(36 + data.len() as u32).to_le_bytes());
    b.extend_from_slice(b"WAVE");
    b.extend_from_slice(b"fmt ");
    b.extend_from_slice(&16u32.to_le_bytes());
    b.extend_from_slice(&format_tag.to_le_bytes());
    b.extend_from_slice(&channels.to_le_bytes());
    b.extend_from_slice(&rate.to_le_bytes());
    b.extend_from_slice(&(rate * block as u32).to_le_bytes());
    b.extend_from_slice(&block.to_le_bytes());
    b.extend_from_slice(&bits.to_le_bytes());
    b.extend_from_slice(b"data");
    b.extend_from_slice(&(data.len() as u32).to_le_bytes());
    b.extend_from_slice(data);
    b
}

fn i16_bytes(samples: &[i16]) -> Vec<u8> {
    samples.iter().flat_map(|s| s.to_le_bytes()).collect()
}

fn write_wav(path: &str, rate: u32, channels: u16, interleaved: &[i16]) {
    std::fs::write(
        path,
        wav_bytes(1, rate, channels, 16, &i16_bytes(interleaved)),
    )
    .unwrap();
}

/// 16-bit codes; the reader decodes code k as k / 32768.
fn pcm(x: &[f64]) -> Vec<i16> {
    x.iter()
        .map(|v| (v * 32768.0).round().clamp(-32768.0, 32767.0) as i16)
        .collect()
}

fn decoded(k: i16) -> f64 {
    k as f64 / 32768.0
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

fn n_samples(dur_s: f64, sr: u32) -> usize {
    (dur_s * sr as f64).round() as usize
}

fn tone_file(dir: &TempDir, name: &str, freq_hz: u32, dur_s: f64) -> String {
    let path = dir.file(name);
    write_wav(
        &path,
        SR,
        1,
        &pcm(&sine(SR, freq_hz, 0.5, n_samples(dur_s, SR))),
    );
    path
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

fn vowel_file(dir: &TempDir) -> String {
    let path = dir.file("vowel.wav");
    let s = vowel(
        SR,
        100,
        &[(700.0, 80.0), (1220.0, 90.0), (2600.0, 120.0)],
        0.3,
    );
    write_wav(&path, SR, 1, &pcm(&s));
    path
}

fn err<T>(r: Result<T, String>) -> String {
    match r {
        Ok(_) => panic!("expected an error"),
        Err(e) => e,
    }
}

/// Half the YIN lag-quantisation step at `f`.
fn yin_tol(f: f64, sr: u32) -> f64 {
    let sr = sr as f64;
    f - sr / (sr / f + 0.5)
}

/// Frame times of a grid starting at sample 0: `len`-sample frames every
/// `hop` samples while the frame fits, timed at their centre sample.
fn grid_times(n_signal: usize, len: usize, hop: usize, rate: f64) -> Vec<f64> {
    if n_signal < len {
        return Vec::new();
    }
    (0..=(n_signal - len) / hop)
        .map(|k| (k * hop + len / 2) as f64 / rate)
        .collect()
}

fn assert_reports_equal(a: &VoiceReportData, b: &VoiceReportData) {
    assert_eq!(a.mean_hnr_db, b.mean_hnr_db);
    assert_eq!(a.n_periods, b.n_periods);
    assert_eq!(a.jitter_local, b.jitter_local);
    assert_eq!(a.shimmer_local, b.shimmer_local);
    assert_eq!(a.median_f0_hz, b.median_f0_hz);
    assert_eq!(a.mean_f0_hz, b.mean_f0_hz);
    assert_eq!(a.sd_f0_hz, b.sd_f0_hz);
}

fn assert_empty_report(r: &VoiceReportData) {
    assert_eq!(r.n_periods, 0);
    assert!(r.mean_hnr_db.is_none());
    assert!(r.jitter_local.is_none());
    assert!(r.shimmer_local.is_none());
    assert!(r.median_f0_hz.is_none());
    assert!(r.mean_f0_hz.is_none());
    assert!(r.sd_f0_hz.is_none());
}

fn assert_spectrograms_equal(a: &SpectrogramData, b: &SpectrogramData) {
    assert_eq!(a.n_frames, b.n_frames);
    assert_eq!(a.n_bins, b.n_bins);
    assert_eq!(a.first_time_s, b.first_time_s);
    assert_eq!(a.time_step_s, b.time_step_s);
    assert_eq!(a.freq_step_hz, b.freq_step_hz);
    assert_eq!(a.values_db, b.values_db);
}

// Version, format and quality

#[test]
fn core_version_and_echo_delegate_to_the_core() {
    let manifest = include_str!("../../../core/Cargo.toml");
    let version = manifest
        .lines()
        .find_map(|l| l.trim_end().strip_prefix("version = \""))
        .and_then(|v| v.strip_suffix('"'))
        .unwrap();
    assert_eq!(core_version(), version);
    assert_eq!(echo("ñandú, \"ok\"\n".to_string()), "ñandú, \"ok\"\n");
}

#[test]
fn wav_info_reports_rate_channels_frames_and_duration() {
    let dir = TempDir::new("wav-info");
    let path = dir.file("stereo.wav");
    write_wav(&path, 22050, 2, &vec![100; 2 * 2205]);
    let info = wav_info(path.clone()).unwrap();
    assert_eq!(info.sample_rate, 22050);
    assert_eq!(info.channels, 2);
    // Frames after the mono mixdown, not interleaved samples.
    assert_eq!(info.n_samples, 2205);
    assert_eq!(info.duration_s, 2205.0 / 22050.0);
    let sound = Sound::load(path).unwrap();
    assert_eq!(sound.sample_rate(), info.sample_rate);
    assert_eq!(sound.channels(), info.channels);
    assert_eq!(sound.duration_s(), info.duration_s);
}

#[test]
fn wav_quality_reports_peak_clipping_and_percentile_snr() {
    let dir = TempDir::new("quality");
    let path = dir.file("levels.wav");
    // Ten 10 ms frames at code 16384 and ten at 164: the 10th and 90th
    // percentiles are those constants. Two samples are clipped.
    let mut s = vec![16384i16; 1600];
    s[500] = 32767;
    s[501] = 32767;
    s.extend(vec![164i16; 1600]);
    write_wav(&path, SR, 1, &s);
    let q = wav_quality(path).unwrap();
    assert!((q.peak_dbfs - 20.0 * (32767.0f64 / 32768.0).log10()).abs() < 1e-12);
    // Codes >= 32766 count as clipped: 2 of 3200 samples.
    assert_eq!(q.clipped_pct, 100.0 * 2.0 / 3200.0);
    let snr = q.est_snr_db.unwrap();
    assert!(
        (snr - 20.0 * (16384.0f64 / 164.0).log10()).abs() < 1e-9,
        "{snr}"
    );
}

#[test]
fn silent_or_short_file_has_no_snr() {
    let dir = TempDir::new("quality-silence");
    let silent = dir.file("silent.wav");
    write_wav(&silent, SR, 1, &vec![0; 3200]);
    let q = wav_quality(silent).unwrap();
    assert_eq!(q.peak_dbfs, -120.0);
    assert_eq!(q.clipped_pct, 0.0);
    assert!(q.est_snr_db.is_none());
    // Nine 10 ms frames are too few for percentiles.
    let short = dir.file("short.wav");
    write_wav(&short, SR, 1, &pcm(&sine(SR, 200, 0.5, 1440)));
    assert!(wav_quality(short).unwrap().est_snr_db.is_none());
}

// Voice report

#[test]
fn voice_report_matches_the_sound_handle() {
    let dir = TempDir::new("voice-agree");
    let path = tone_file(&dir, "tone.wav", 200, 0.3);
    let free = voice_report(path.clone(), 75.0, 600.0).unwrap();
    let sound = Sound::load(path).unwrap();
    let dur = sound.duration_s();
    assert_reports_equal(&free, &sound.voice_report(0.0, dur, 75.0, 600.0, None));
    // The recording's own track gives the same report.
    let track = sound.f0(0.01, 75.0, 600.0);
    assert_reports_equal(
        &free,
        &sound.voice_report(0.0, dur, 75.0, 600.0, Some(track)),
    );
}

#[test]
fn voice_report_of_a_pure_tone() {
    let dir = TempDir::new("voice-tone");
    let path = tone_file(&dir, "tone.wav", 200, 0.3);
    let r = voice_report(path, 75.0, 600.0).unwrap();
    let tol = yin_tol(200.0, SR);
    assert!((r.median_f0_hz.unwrap() - 200.0).abs() <= tol);
    assert!((r.mean_f0_hz.unwrap() - 200.0).abs() <= tol);
    assert!(r.sd_f0_hz.unwrap() < tol);
    // HNR is capped at 60 dB.
    let hnr = r.mean_hnr_db.unwrap();
    assert!(hnr > 0.0 && hnr < 60.0, "{hnr}");
}

#[test]
#[ignore = "known limitation: waveform matching finds no pulse within half a period of either end of the signal, so the 0.3 s tone reads 58 of its 59 periods (Praat 56); edge pulses that find it were not adopted (docs/VALIDATION.md)"]
fn voice_report_counts_every_period_of_a_pure_tone() {
    let dir = TempDir::new("voice-tone-periods");
    let path = tone_file(&dir, "tone.wav", 200, 0.3);
    let r = voice_report(path, 75.0, 600.0).unwrap();
    // Positive peaks at samples 20 + 80 m below 4800: 60 pulses, 59 periods.
    assert_eq!(r.n_periods, 59);
}

#[test]
fn a_pure_tone_has_no_jitter_or_shimmer() {
    let dir = TempDir::new("voice-tone-perturbation");
    let path = tone_file(&dir, "tone.wav", 200, 0.3);
    let r = voice_report(path, 75.0, 600.0).unwrap();
    assert!(r.jitter_local.unwrap() < 1e-9, "{:?}", r.jitter_local);
    assert!(r.shimmer_local.unwrap() < 1e-12, "{:?}", r.shimmer_local);
}

#[test]
fn sound_voice_report_clamps_the_range() {
    let dir = TempDir::new("voice-clamp");
    let sound = Sound::load(tone_file(&dir, "tone.wav", 200, 0.3)).unwrap();
    let dur = sound.duration_s();
    let whole = sound.voice_report(0.0, dur, 75.0, 600.0, None);
    assert_reports_equal(
        &whole,
        &sound.voice_report(-1.0, dur + 1.0, 75.0, 600.0, None),
    );
    for (t0, t1) in [(0.2, 0.1), (0.1, 0.1), (dur + 1.0, dur + 2.0), (-2.0, -1.0)] {
        assert_empty_report(&sound.voice_report(t0, t1, 75.0, 600.0, None));
    }
}

#[test]
fn sound_voice_report_uses_frames_in_range() {
    let dir = TempDir::new("voice-track");
    let sound = Sound::load(tone_file(&dir, "tone.wav", 200, 0.3)).unwrap();
    let times: Vec<f64> = (0..30).map(|k| 0.005 + 0.01 * k as f64).collect();
    let f0_hz = times
        .iter()
        .map(|&t| {
            if (0.1..=0.2).contains(&t) {
                150.0
            } else {
                400.0
            }
        })
        .collect();
    let r = sound.voice_report(
        0.1,
        0.2,
        75.0,
        600.0,
        Some(F0TrackData {
            times_s: times,
            f0_hz,
        }),
    );
    // Ten frames (0.105 .. 0.195 s) fall in the range, all at 150 Hz.
    assert_eq!(r.median_f0_hz, Some(150.0));
    assert_eq!(r.mean_f0_hz, Some(150.0));
    assert_eq!(r.sd_f0_hz, Some(0.0));
}

#[test]
fn sound_voice_report_tracks_a_subrange_afresh() {
    let dir = TempDir::new("voice-subrange");
    let path = dir.file("steps.wav");
    let mut s = sine(SR, 200, 0.5, n_samples(0.3, SR));
    s.extend(sine(SR, 300, 0.5, n_samples(0.3, SR)));
    write_wav(&path, SR, 1, &pcm(&s));
    let sound = Sound::load(path).unwrap();
    let low = sound.voice_report(0.0, 0.25, 75.0, 600.0, None);
    let high = sound.voice_report(0.35, 0.6, 75.0, 600.0, None);
    assert!((low.median_f0_hz.unwrap() - 200.0).abs() <= yin_tol(200.0, SR));
    assert!((high.median_f0_hz.unwrap() - 300.0).abs() <= yin_tol(300.0, SR));
}

// F0 and pitch edits

#[test]
fn f0_track_matches_the_sound_handle() {
    let dir = TempDir::new("f0");
    let path = tone_file(&dir, "tone.wav", 200, 0.3);
    let sound = Sound::load(path.clone()).unwrap();
    let n = n_samples(0.3, SR);
    for (step, floor) in [(0.01, 75.0), (0.005, 100.0)] {
        let free = f0_track(path.clone(), step, floor, 600.0).unwrap();
        let handle = sound.f0(step, floor, 600.0);
        assert_eq!(free.times_s, handle.times_s);
        assert_eq!(free.f0_hz, handle.f0_hz);
        // Twice the longest lag, ceil(sr / floor), plus the 33 lags that the
        // interpolation reads.
        let len = 2 * (SR as f64 / floor).ceil() as usize + 33;
        let hop = (step * SR as f64).round() as usize;
        assert_eq!(free.times_s, grid_times(n, len, hop, SR as f64));
        for f in &free.f0_hz {
            assert!((f - 200.0).abs() <= yin_tol(200.0, SR), "{f}");
        }
    }
}

#[test]
fn f0_candidates_contain_the_path() {
    let dir = TempDir::new("candidates");
    let sound = Sound::load(tone_file(&dir, "tone.wav", 200, 0.3)).unwrap();
    let c = sound.f0_candidates(0.01, 75.0, 600.0);
    let k = c.max_candidates as usize;
    assert_eq!(k, openphon_core::pitch::MAX_VOICED_CANDIDATES);
    assert_eq!(c.f0_hz.len(), c.times_s.len());
    assert_eq!(c.candidates_hz.len(), c.times_s.len() * k);
    let path = sound.f0(0.01, 75.0, 600.0);
    assert_eq!(c.times_s, path.times_s);
    assert_eq!(c.f0_hz, path.f0_hz);
    for (i, &f) in c.f0_hz.iter().enumerate() {
        let row = &c.candidates_hz[i * k..(i + 1) * k];
        let filled = row.iter().take_while(|&&v| v > 0.0).count();
        assert!(row[filled..].iter().all(|&v| v == 0.0), "{row:?}");
        assert!(
            row[..filled].iter().all(|&v| (75.0..=600.0).contains(&v)),
            "{row:?}"
        );
        if f > 0.0 {
            assert!(row[..filled].contains(&f), "path {f} not among {row:?}");
        }
        // The octave bias ranks 200 Hz ahead of its 100 Hz subharmonic.
        assert!((row[0] - 200.0).abs() <= yin_tol(200.0, SR), "{row:?}");
    }
}

#[test]
fn pitch_edits_format_then_parse_round_trips() {
    let text = format_pitch_edits(PitchEditsData {
        time_step_s: 0.005,
        f0_min_hz: 60.0,
        f0_max_hz: 500.0,
        times_s: vec![0.0125, 0.135, 1.5],
        f0_hz: vec![210.5, 0.0, 99.125],
    });
    assert_eq!(
        text,
        "# openphon pitch edits 1; time_step_s=0.005; f0_min_hz=60; f0_max_hz=500\n\
         time_s,f0_hz\n0.012500,210.500\n0.135000,0.000\n1.500000,99.125\n"
    );
    let back = parse_pitch_edits(text).unwrap();
    assert_eq!(back.time_step_s, 0.005);
    assert_eq!(back.f0_min_hz, 60.0);
    assert_eq!(back.f0_max_hz, 500.0);
    assert_eq!(back.times_s, vec![0.0125, 0.135, 1.5]);
    assert_eq!(back.f0_hz, vec![210.5, 0.0, 99.125]);
    let empty = parse_pitch_edits(format_pitch_edits(PitchEditsData {
        time_step_s: 0.01,
        f0_min_hz: 75.0,
        f0_max_hz: 600.0,
        times_s: vec![],
        f0_hz: vec![],
    }))
    .unwrap();
    assert!(empty.times_s.is_empty() && empty.f0_hz.is_empty());
}

#[test]
fn format_pitch_edits_rounds_to_the_file_precision() {
    // The documented layout keeps microseconds and millihertz.
    let back = parse_pitch_edits(format_pitch_edits(PitchEditsData {
        time_step_s: 0.01,
        f0_min_hz: 75.0,
        f0_max_hz: 600.0,
        times_s: vec![0.1234567],
        f0_hz: vec![123.4567],
    }))
    .unwrap();
    assert_eq!(back.times_s, vec![0.123457]);
    assert_eq!(back.f0_hz, vec![123.457]);
}

#[test]
fn parse_pitch_edits_rejects_foreign_and_malformed_text() {
    let head = "# openphon pitch edits 1; time_step_s=0.01; f0_min_hz=75; f0_max_hz=600\n";
    let cases = [
        String::new(),
        "time_s,f0_hz\n0.1,100\n".to_string(),
        "# openphon pitch edits 2; time_step_s=0.01; f0_min_hz=75; f0_max_hz=600\ntime_s,f0_hz\n"
            .to_string(),
        "# openphon pitch edits 1; time_step_s=0.01; f0_min_hz=75\ntime_s,f0_hz\n".to_string(),
        "# openphon pitch edits 1; time_step_s=0.01; f0_min_hz=low; f0_max_hz=600\ntime_s,f0_hz\n"
            .to_string(),
        format!("{head}0.1,100\n"),
        format!("{head}time_s,f0_hz\n0.1\n"),
        format!("{head}time_s,f0_hz\n0.1,abc\n"),
        format!("{head}time_s,f0_hz\n0.1,-1\n"),
        format!("{head}time_s,f0_hz\nnan,100\n"),
        format!("{head}time_s,f0_hz\n0.1,inf\n"),
    ];
    for text in cases {
        assert!(
            parse_pitch_edits(text.clone()).is_err(),
            "accepted {text:?}"
        );
    }
}

#[test]
fn pitch_edits_path_replaces_the_extension() {
    assert_eq!(
        pitch_edits_path("/a/b/take 1.wav".into()),
        "/a/b/take 1.pitchedits.csv"
    );
    assert_eq!(pitch_edits_path("rec.WAV".into()), "rec.pitchedits.csv");
    assert_eq!(
        pitch_edits_path("dir.v2/rec".into()),
        "dir.v2/rec.pitchedits.csv"
    );
}

// Intensity

#[test]
fn intensity_track_matches_the_handle() {
    let dir = TempDir::new("intensity");
    let path = dir.file("dc.wav");
    let n = 4800;
    write_wav(&path, SR, 1, &vec![8192; n]);
    let sound = Sound::load(path.clone()).unwrap();
    // Normalised Hann weights keep a constant's mean square: 0.25 Pa.
    let want = 20.0 * (0.25f64 / 2e-5).log10();
    for (step, min_pitch) in [(0.01, 100.0), (0.02, 200.0)] {
        let free = intensity_track(path.clone(), step, min_pitch).unwrap();
        let handle = sound.intensity(step, min_pitch);
        assert_eq!(free.times_s, handle.times_s);
        assert_eq!(free.db, handle.db);
        // Window 3.2 / min_pitch seconds.
        let len = (3.2 / min_pitch * SR as f64).round() as usize;
        let hop = (step * SR as f64).round() as usize;
        assert_eq!(free.times_s, grid_times(n, len, hop, SR as f64));
        for db in &free.db {
            assert!((db - want).abs() < 1e-9, "{db}");
        }
    }
}

// Spectrogram

#[test]
fn compute_spectrogram_layout_follows_the_parameters() {
    let dir = TempDir::new("spectrogram");
    let n = n_samples(0.3, SR);
    let path = dir.file("tone.wav");
    write_wav(&path, SR, 1, &pcm(&sine(SR, 1000, 0.5, n)));
    let sg = compute_spectrogram(path.clone(), 0.005, 0.002, 5000.0, 0.0).unwrap();
    // Window of 2 * 5 ms = 160 samples, FFT of 256: 62.5 Hz bins up to
    // 5000 Hz. 32-sample hop; first centre at sample 80.
    assert_eq!(sg.freq_step_hz, 62.5);
    assert_eq!(sg.n_bins, 81);
    assert_eq!(sg.first_time_s, 80.0 / SR as f64);
    assert_eq!(sg.time_step_s, 32.0 / SR as f64);
    assert_eq!(sg.n_frames as usize, (n - 160) / 32 + 1);
    assert_eq!(sg.values_db.len(), (sg.n_frames * sg.n_bins) as usize);
    let bins = sg.n_bins as usize;
    for frame in sg.values_db.chunks(bins) {
        let peak = (0..bins)
            .max_by(|&a, &b| frame[a].total_cmp(&frame[b]))
            .unwrap();
        assert_eq!(peak, 16, "1000 Hz is bin 16");
    }
    let nyquist = compute_spectrogram(path, 0.005, 0.002, 20000.0, 0.0).unwrap();
    assert_eq!(nyquist.n_bins, 129);
}

#[test]
fn spectrogram_range_covering_the_file_equals_the_whole_spectrogram() {
    let dir = TempDir::new("spectrogram-full");
    let path = tone_file(&dir, "tone.wav", 1000, 0.3);
    let sound = Sound::load(path.clone()).unwrap();
    for pre in [0.0, 50.0] {
        let whole = compute_spectrogram(path.clone(), 0.005, 0.002, 5000.0, pre).unwrap();
        let dur = sound.duration_s();
        assert_spectrograms_equal(
            &whole,
            &sound.spectrogram_range(0.0, dur, 0.005, 0.002, 5000.0, pre),
        );
        assert_spectrograms_equal(
            &whole,
            &sound.spectrogram_range(-1.0, dur + 1.0, 0.005, 0.002, 5000.0, pre),
        );
    }
}

#[test]
fn spectrogram_range_is_a_slice_of_the_whole() {
    let dir = TempDir::new("spectrogram-slice");
    let path = dir.file("chirp.wav");
    let mut s = sine(SR, 700, 0.5, n_samples(0.15, SR));
    s.extend(sine(SR, 2200, 0.3, n_samples(0.15, SR)));
    write_wav(&path, SR, 1, &pcm(&s));
    let sound = Sound::load(path.clone()).unwrap();
    for pre in [0.0, 50.0] {
        let whole = compute_spectrogram(path.clone(), 0.005, 0.002, 5000.0, pre).unwrap();
        let part = sound.spectrogram_range(0.1, 0.2, 0.005, 0.002, 5000.0, pre);
        assert_eq!(part.n_bins, whole.n_bins);
        assert_eq!(part.time_step_s, whole.time_step_s);
        let step = part.time_step_s;
        let last = part.first_time_s + (part.n_frames - 1) as f64 * step;
        // Frames whose centres lie in [0.1, 0.2], on the whole-file grid.
        assert!(part.first_time_s >= 0.1 - 1e-12 && part.first_time_s - step < 0.1);
        assert!(last <= 0.2 + 1e-12 && last + step > 0.2);
        let k0 = ((part.first_time_s - whole.first_time_s) / step).round() as usize;
        let bins = whole.n_bins as usize;
        let n = part.n_frames as usize;
        assert_eq!(
            part.values_db,
            whole.values_db[k0 * bins..(k0 + n) * bins].to_vec(),
            "pre-emphasis {pre}"
        );
    }
}

#[test]
fn spectrogram_range_reversed_or_outside_is_empty() {
    let dir = TempDir::new("spectrogram-empty");
    let sound = Sound::load(tone_file(&dir, "tone.wav", 1000, 0.3)).unwrap();
    let whole = sound.spectrogram_range(0.0, 1.0, 0.005, 0.002, 5000.0, 0.0);
    for (t0, t1) in [(0.2, 0.1), (5.0, 6.0)] {
        let sg = sound.spectrogram_range(t0, t1, 0.005, 0.002, 5000.0, 0.0);
        assert_eq!(sg.n_frames, 0, "{t0}..{t1}");
        assert!(sg.values_db.is_empty());
        assert_eq!(sg.n_bins, whole.n_bins);
        assert_eq!(sg.freq_step_hz, whole.freq_step_hz);
        assert_eq!(sg.time_step_s, whole.time_step_s);
    }
}

// Formants

#[test]
fn formant_track_layout_matches_the_handle() {
    let dir = TempDir::new("formants");
    let path = vowel_file(&dir);
    let sound = Sound::load(path.clone()).unwrap();
    let n = n_samples(0.3, SR);
    for (max, limit) in [(3u32, None), (5, None), (3, Some(400.0)), (5, Some(400.0))] {
        let free = formant_track(path.clone(), 0.01, max, 5500.0, limit).unwrap();
        let handle = sound.formants(0.01, max, 5500.0, limit);
        assert_eq!(free.max_formants, max);
        assert_eq!(free.times_s, handle.times_s);
        assert_eq!(free.formants_hz, handle.formants_hz);
        assert_eq!(free.bandwidths_hz, handle.bandwidths_hz);
        // Resampled to 11 kHz; 50 ms physical window; 110-sample hop.
        let n_work = (n as f64 * 11000.0 / SR as f64).floor() as usize;
        assert_eq!(free.times_s, grid_times(n_work, 550, 110, 11000.0));
        let m = max as usize;
        assert_eq!(free.formants_hz.len(), free.times_s.len() * m);
        assert_eq!(free.bandwidths_hz.len(), free.times_s.len() * m);
        for (f, b) in free.formants_hz.chunks(m).zip(free.bandwidths_hz.chunks(m)) {
            let filled = f.iter().take_while(|&&v| v > 0.0).count();
            assert!(f[filled..].iter().all(|&v| v == 0.0), "{f:?}");
            assert!(f[..filled].windows(2).all(|w| w[0] < w[1]), "{f:?}");
            let limit = limit.unwrap_or(f64::INFINITY);
            assert!(b[..filled].iter().all(|&v| v > 0.0 && v <= limit), "{b:?}");
            assert!(b[filled..].iter().all(|&v| v == 0.0), "{b:?}");
        }
    }
}

/// cli/tests/cli.rs expects the same values of the same file.
#[test]
fn formants_match_the_command_line() {
    let dir = TempDir::new("formants-cli");
    let path = vowel_file(&dir);
    for (limit, want) in [
        (None, [717.100, 1217.199, 2046.346, 2613.969, 3875.632]),
        (Some(400.0), [717.100, 1217.199, 2613.969, 0.0, 0.0]),
    ] {
        let t = formant_track(path.clone(), 0.01, 5, 5500.0, limit).unwrap();
        assert!((t.times_s[12] - 0.145).abs() < 1e-9);
        for (got, want) in t.formants_hz[12 * 5..13 * 5].iter().zip(want) {
            assert!((got - want).abs() <= 0.1, "{limit:?}: {got} vs {want}");
        }
    }
}

#[test]
fn formants_of_silence_are_zero_padded() {
    let dir = TempDir::new("formants-silence");
    let path = dir.file("silence.wav");
    write_wav(&path, SR, 1, &vec![0; 4800]);
    let t = formant_track(path.clone(), 0.01, 4, 5500.0, None).unwrap();
    assert!(!t.times_s.is_empty());
    assert_eq!(t.formants_hz, vec![0.0; t.times_s.len() * 4]);
    assert_eq!(t.bandwidths_hz, vec![0.0; t.times_s.len() * 4]);
    let none = formant_track(path, 0.01, 0, 5500.0, None).unwrap();
    assert!(!none.times_s.is_empty());
    assert!(none.formants_hz.is_empty() && none.bandwidths_hz.is_empty());
}

// Waveform envelope

#[test]
fn envelope_of_a_ramp_has_exact_bucket_extrema() {
    let dir = TempDir::new("envelope-ramp");
    let path = dir.file("ramp.wav");
    let codes: Vec<i16> = (0..4000).collect();
    write_wav(&path, 8000, 1, &codes);
    let sound = Sound::load(path).unwrap();
    // 0.5 s in four 0.125 s buckets: samples 1000 b .. 1000 b + 999.
    let env = sound.envelope(0.0, 0.5, 4);
    assert_eq!(env.min.len(), 4);
    assert_eq!(env.max.len(), 4);
    for b in 0..4 {
        assert_eq!(env.min[b], decoded(1000 * b as i16) as f32);
        assert_eq!(env.max[b], decoded(1000 * b as i16 + 999) as f32);
    }
}

#[test]
fn envelope_buckets_outside_the_file_are_zero() {
    let dir = TempDir::new("envelope-range");
    let path = dir.file("ramp.wav");
    let codes: Vec<i16> = (1..=4000).collect();
    write_wav(&path, 8000, 1, &codes);
    let sound = Sound::load(path).unwrap();
    let env = sound.envelope(-0.25, 0.75, 4);
    assert_eq!((env.min[0], env.max[0]), (0.0, 0.0));
    assert_eq!(
        (env.min[1], env.max[1]),
        (decoded(1) as f32, decoded(2000) as f32)
    );
    assert_eq!(
        (env.min[2], env.max[2]),
        (decoded(2001) as f32, decoded(4000) as f32)
    );
    assert_eq!((env.min[3], env.max[3]), (0.0, 0.0));
    let reversed = sound.envelope(0.4, 0.1, 5);
    assert_eq!(reversed.min, vec![0.0; 5]);
    assert_eq!(reversed.max, vec![0.0; 5]);
    let none = sound.envelope(0.0, 0.5, 0);
    assert!(none.min.is_empty() && none.max.is_empty());
}

#[test]
fn envelope_buckets_partition_the_samples() {
    let dir = TempDir::new("envelope-tone");
    let path = dir.file("tone.wav");
    let codes = pcm(&sine(8000, 440, 0.8, 400));
    write_wav(&path, 8000, 1, &codes);
    let sound = Sound::load(path).unwrap();
    // 1000 buckets over 400 samples.
    let env = sound.envelope(0.0, 0.05, 1000);
    assert_eq!(env.min.len(), 1000);
    assert!(env.min.iter().zip(&env.max).all(|(lo, hi)| lo <= hi));
    let hi = env.max.iter().copied().fold(f32::MIN, f32::max);
    let lo = env.min.iter().copied().fold(f32::MAX, f32::min);
    assert_eq!(hi, decoded(*codes.iter().max().unwrap()) as f32);
    assert_eq!(lo, decoded(*codes.iter().min().unwrap()) as f32);
}

// Range export

#[test]
fn export_range_wav_writes_16_bit_mono() {
    let dir = TempDir::new("export");
    let src = dir.file("stereo.wav");
    let n = n_samples(0.3, SR);
    let left = pcm(&sine(SR, 200, 0.5, n));
    let right = pcm(&sine(SR, 300, 0.25, n));
    let interleaved: Vec<i16> = left
        .iter()
        .zip(&right)
        .flat_map(|(&l, &r)| [l, r])
        .collect();
    write_wav(&src, SR, 2, &interleaved);
    let sound = Sound::load(src).unwrap();
    let out = dir.file("cut.wav");
    sound.export_range_wav(0.1, 0.2, out.clone()).unwrap();
    let bytes = std::fs::read(&out).unwrap();
    assert_eq!(&bytes[20..24], &[1, 0, 1, 0], "PCM, mono");
    assert_eq!(&bytes[34..36], &[16, 0], "16 bits");
    let info = wav_info(out.clone()).unwrap();
    assert_eq!(info.sample_rate, SR);
    assert_eq!(info.channels, 1);
    // round(0.1 * 16000) .. round(0.2 * 16000).
    assert_eq!(info.n_samples, 1600);
    assert_eq!(info.duration_s, 0.1);
    let got = openphon_core::wav::WavData::from_file(&out)
        .unwrap()
        .samples;
    // The stereo mean can fall halfway between two 16-bit codes.
    let tol = 0.5 / 32768.0;
    for (i, g) in got.iter().enumerate() {
        let j = 1600 + i;
        let want = (decoded(left[j]) + decoded(right[j])) / 2.0;
        assert!((g - want).abs() <= tol, "sample {i}: {g} vs {want}");
    }
}

#[test]
fn export_range_wav_clamps_and_rejects_empty_ranges() {
    let dir = TempDir::new("export-clamp");
    let sound = Sound::load(tone_file(&dir, "tone.wav", 200, 0.3)).unwrap();
    let dur = sound.duration_s();
    let all = dir.file("all.wav");
    sound
        .export_range_wav(-1.0, dur + 5.0, all.clone())
        .unwrap();
    assert_eq!(wav_info(all).unwrap().n_samples, n_samples(0.3, SR) as u64);
    for (i, (t0, t1)) in [(0.2, 0.1), (0.15, 0.15), (dur + 1.0, dur + 2.0)]
        .into_iter()
        .enumerate()
    {
        let out = dir.file(&format!("empty{i}.wav"));
        assert_eq!(
            err(sound.export_range_wav(t0, t1, out.clone())),
            "empty selection"
        );
        assert!(!std::path::Path::new(&out).exists());
    }
    let unwritable = dir.file("no/such/dir/cut.wav");
    let e = err(sound.export_range_wav(0.0, 0.1, unwritable.clone()));
    assert!(e.starts_with(&unwritable), "{e}");
}

// TextGrid

fn sample_grid() -> TextGridData {
    TextGridData {
        xmin: 0.0,
        xmax: 1.0,
        tiers: vec![
            TextGridTierData {
                is_point: false,
                name: "phones".into(),
                xmin: 0.0,
                xmax: 1.0,
                xmins: vec![0.0, 0.1, 1.0 / 3.0, 0.6],
                xmaxs: vec![0.1, 1.0 / 3.0, 0.6, 1.0],
                texts: vec![
                    String::new(),
                    "say \"hi\", ok".into(),
                    "ñandú ˈa".into(),
                    "two\nlines".into(),
                ],
            },
            TextGridTierData {
                is_point: true,
                name: "tones \"T\"".into(),
                xmin: 0.0,
                xmax: 1.0,
                xmins: vec![0.25, 0.75],
                xmaxs: vec![],
                texts: vec!["H*".into(), String::new()],
            },
        ],
    }
}

fn assert_grids_equal(a: &TextGridData, b: &TextGridData) {
    assert_eq!(a.xmin, b.xmin);
    assert_eq!(a.xmax, b.xmax);
    assert_eq!(a.tiers.len(), b.tiers.len());
    for (x, y) in a.tiers.iter().zip(&b.tiers) {
        assert_eq!(x.is_point, y.is_point);
        assert_eq!(x.name, y.name);
        assert_eq!(x.xmin, y.xmin);
        assert_eq!(x.xmax, y.xmax);
        assert_eq!(x.xmins, y.xmins);
        assert_eq!(x.xmaxs, y.xmaxs);
        assert_eq!(x.texts, y.texts);
    }
}

#[test]
fn text_grid_write_then_read_round_trips() {
    let dir = TempDir::new("textgrid-rt");
    let path = dir.file("rt.TextGrid");
    write_text_grid(path.clone(), sample_grid()).unwrap();
    assert!(std::fs::read(&path)
        .unwrap()
        .starts_with(b"\xEF\xBB\xBFFile type = \"ooTextFile\""));
    assert_grids_equal(&read_text_grid(path).unwrap(), &sample_grid());
}

#[test]
fn text_grid_without_tiers_round_trips() {
    let dir = TempDir::new("textgrid-empty");
    let path = dir.file("empty.TextGrid");
    let grid = TextGridData {
        xmin: 0.5,
        xmax: 2.25,
        tiers: vec![],
    };
    write_text_grid(path.clone(), grid).unwrap();
    let back = read_text_grid(path).unwrap();
    assert_eq!((back.xmin, back.xmax), (0.5, 2.25));
    assert!(back.tiers.is_empty());
}

const PRAAT_LONG: &str = concat!(
    "File type = \"ooTextFile\"\n",
    "Object class = \"TextGrid\"\n",
    "\n",
    "xmin = 0 \n",
    "xmax = 1 \n",
    "tiers? <exists> \n",
    "size = 2 \n",
    "item []: \n",
    "    item [1]:\n",
    "        class = \"IntervalTier\" \n",
    "        name = \"words\" \n",
    "        xmin = 0 \n",
    "        xmax = 1 \n",
    "        intervals: size = 2 \n",
    "        intervals [1]:\n",
    "            xmin = 0 \n",
    "            xmax = 0.4 \n",
    "            text = \"casa\" \n",
    "        intervals [2]:\n",
    "            xmin = 0.4 \n",
    "            xmax = 1 \n",
    "            text = \"\" \n",
    "    item [2]:\n",
    "        class = \"TextTier\" \n",
    "        name = \"tones\" \n",
    "        xmin = 0 \n",
    "        xmax = 1 \n",
    "        points: size = 2 \n",
    "        points [1]:\n",
    "            number = 0.25 \n",
    "            mark = \"H*\" \n",
    "        points [2]:\n",
    "            number = 0.75 \n",
    "            mark = \"L%\" \n",
);

const PRAAT_SHORT: &str = "File type = \"ooTextFile\"
Object class = \"TextGrid\"

0
1
<exists>
2
\"IntervalTier\"
\"words\"
0
1
2
0
0.4
\"casa\"
0.4
1
\"\"
\"TextTier\"
\"tones\"
0
1
2
0.25
\"H*\"
0.75
\"L%\"
";

fn praat_grid() -> TextGridData {
    TextGridData {
        xmin: 0.0,
        xmax: 1.0,
        tiers: vec![
            TextGridTierData {
                is_point: false,
                name: "words".into(),
                xmin: 0.0,
                xmax: 1.0,
                xmins: vec![0.0, 0.4],
                xmaxs: vec![0.4, 1.0],
                texts: vec!["casa".into(), String::new()],
            },
            TextGridTierData {
                is_point: true,
                name: "tones".into(),
                xmin: 0.0,
                xmax: 1.0,
                xmins: vec![0.25, 0.75],
                xmaxs: vec![],
                texts: vec!["H*".into(), "L%".into()],
            },
        ],
    }
}

#[test]
fn read_text_grid_accepts_every_praat_form() {
    let dir = TempDir::new("textgrid-read");
    let long = dir.file("long.TextGrid");
    let short = dir.file("short.TextGrid");
    let utf16 = dir.file("utf16.TextGrid");
    std::fs::write(&long, PRAAT_LONG).unwrap();
    std::fs::write(&short, PRAAT_SHORT).unwrap();
    let mut b = vec![0xFF, 0xFE];
    b.extend(PRAAT_LONG.encode_utf16().flat_map(|u| u.to_le_bytes()));
    std::fs::write(&utf16, b).unwrap();
    for path in [long, short, utf16] {
        assert_grids_equal(&read_text_grid(path).unwrap(), &praat_grid());
    }
}

#[test]
fn text_grid_errors_are_err_with_the_path() {
    let dir = TempDir::new("textgrid-errors");
    let missing = dir.file("missing.TextGrid");
    assert!(err(read_text_grid(missing.clone())).starts_with(&missing));
    let cases = [
        (
            "pitch",
            "File type = \"ooTextFile\"\nObject class = \"Pitch 1\"\n\nxmin = 0\n".to_string(),
        ),
        ("truncated", PRAAT_LONG[..PRAAT_LONG.len() / 2].to_string()),
        ("class", PRAAT_LONG.replace("\"TextTier\"", "\"Tier\"")),
        ("binary", "\u{0}\u{1}\u{2}garbage".to_string()),
    ];
    for (name, body) in cases {
        let path = dir.file(&format!("{name}.TextGrid"));
        std::fs::write(&path, body).unwrap();
        let e = err(read_text_grid(path.clone()));
        assert!(
            e.starts_with(&path) && e.contains("TextGrid parse error"),
            "{name}: {e}"
        );
    }
    let unwritable = dir.file("no/such/dir/out.TextGrid");
    assert!(err(write_text_grid(unwritable.clone(), praat_grid())).starts_with(&unwritable));
}

// Bad paths and bad files

/// Every bridge function that opens a WAV, reduced to its error.
fn open_with_every_loader(path: &str) -> Vec<(&'static str, Result<(), String>)> {
    let p = || path.to_string();
    vec![
        ("wav_info", wav_info(p()).map(|_| ())),
        ("wav_quality", wav_quality(p()).map(|_| ())),
        ("voice_report", voice_report(p(), 75.0, 600.0).map(|_| ())),
        ("f0_track", f0_track(p(), 0.01, 75.0, 600.0).map(|_| ())),
        (
            "intensity_track",
            intensity_track(p(), 0.01, 100.0).map(|_| ()),
        ),
        (
            "compute_spectrogram",
            compute_spectrogram(p(), 0.005, 0.002, 5000.0, 0.0).map(|_| ()),
        ),
        (
            "formant_track",
            formant_track(p(), 0.01, 5, 5500.0, None).map(|_| ()),
        ),
        ("Sound::load", Sound::load(p()).map(|_| ())),
    ]
}

#[test]
fn missing_files_are_err_naming_the_path() {
    let dir = TempDir::new("missing");
    let path = dir.file("nothing.wav");
    for (name, r) in open_with_every_loader(&path) {
        let e = err(r);
        assert!(e.starts_with(&format!("{path}: ")), "{name}: {e}");
    }
}

#[test]
fn malformed_wav_files_are_err_with_the_reason() {
    let dir = TempDir::new("malformed");
    let good = wav_bytes(1, SR, 1, 16, &i16_bytes(&[0, 100, -100, 200]));
    let mut eight_bit = good.clone();
    eight_bit[34] = 8;
    let mut zero_channels = good.clone();
    zero_channels[22] = 0;
    let mut short_fmt = b"RIFF\0\0\0\0WAVEfmt \x08\0\0\0".to_vec();
    short_fmt.extend_from_slice(&good[20..28]);
    short_fmt.extend_from_slice(&good[36..]);
    let mut no_data = good[..36].to_vec();
    no_data.extend_from_slice(b"LIST\x04\0\0\0INFO");
    let cases: Vec<(&str, Vec<u8>, &str)> = vec![
        ("empty", Vec::new(), "not a RIFF/WAVE file"),
        (
            "riff-only",
            b"RIFF\0\0\0\0".to_vec(),
            "not a RIFF/WAVE file",
        ),
        (
            "aiff",
            b"FORM\0\0\0\x12AIFFCOMM".to_vec(),
            "not a RIFF/WAVE file",
        ),
        ("short-fmt", short_fmt, "missing fmt chunk"),
        ("no-data", no_data, "missing data chunk"),
        ("8bit", eight_bit, "unsupported bit depth 8"),
        (
            "alaw",
            wav_bytes(6, SR, 1, 8, &[0; 8]),
            "unsupported audio format tag 6",
        ),
        (
            "float64",
            wav_bytes(3, SR, 1, 64, &[0; 16]),
            "unsupported bit depth 64",
        ),
        ("zero-ch", zero_channels, "zero channels"),
    ];
    for (case, bytes, reason) in cases {
        let path = dir.file(&format!("{case}.wav"));
        std::fs::write(&path, bytes).unwrap();
        for (name, r) in open_with_every_loader(&path) {
            let e = err(r);
            assert!(
                e.starts_with(&path) && e.contains(reason),
                "{case}/{name}: {e}"
            );
        }
    }
}

#[test]
fn a_header_only_wav_is_analysed_without_panicking() {
    let dir = TempDir::new("header-only");
    let path = dir.file("empty.wav");
    write_wav(&path, SR, 1, &[]);
    let p = || path.clone();
    let info = wav_info(p()).unwrap();
    assert_eq!((info.n_samples, info.duration_s), (0, 0.0));
    let q = wav_quality(p()).unwrap();
    assert_eq!(
        (q.peak_dbfs, q.clipped_pct, q.est_snr_db),
        (-120.0, 0.0, None)
    );
    assert_empty_report(&voice_report(p(), 75.0, 600.0).unwrap());
    let f0 = f0_track(p(), 0.01, 75.0, 600.0).unwrap();
    assert!(f0.times_s.is_empty() && f0.f0_hz.is_empty());
    let int = intensity_track(p(), 0.01, 100.0).unwrap();
    assert_eq!(int.times_s.len(), int.db.len());
    let sg = compute_spectrogram(p(), 0.005, 0.002, 5000.0, 0.0).unwrap();
    assert!(sg.n_frames == 0 && sg.values_db.is_empty());
    let fm = formant_track(p(), 0.01, 5, 5500.0, None).unwrap();
    assert!(fm.times_s.is_empty() && fm.formants_hz.is_empty());

    let sound = Sound::load(p()).unwrap();
    assert_eq!(sound.duration_s(), 0.0);
    let env = sound.envelope(0.0, 1.0, 3);
    assert_eq!((env.min, env.max), (vec![0.0; 3], vec![0.0; 3]));
    assert_eq!(
        sound
            .spectrogram_range(0.0, 1.0, 0.005, 0.002, 5000.0, 0.0)
            .n_frames,
        0
    );
    assert!(sound.f0(0.01, 75.0, 600.0).times_s.is_empty());
    assert!(sound
        .f0_candidates(0.01, 75.0, 600.0)
        .candidates_hz
        .is_empty());
    assert_empty_report(&sound.voice_report(0.0, 1.0, 75.0, 600.0, None));
    assert!(sound.formants(0.01, 5, 5500.0, None).times_s.is_empty());
    assert_eq!(
        err(sound.export_range_wav(0.0, 1.0, dir.file("cut.wav"))),
        "empty selection"
    );
}

#[test]
fn non_finite_float_samples_are_refused_by_every_loader() {
    let dir = TempDir::new("non-finite");
    let path = dir.file("float.wav");
    let mut s: Vec<f32> = sine(SR, 200, 0.5, 4800).iter().map(|&v| v as f32).collect();
    s[1000] = f32::NAN;
    let data: Vec<u8> = s.iter().flat_map(|v| v.to_le_bytes()).collect();
    std::fs::write(&path, wav_bytes(3, SR, 1, 32, &data)).unwrap();
    for (name, r) in open_with_every_loader(&path) {
        let e = r.expect_err(name);
        assert!(
            e.contains(&path) && e.contains("NaN or infinite"),
            "{name}: {e}"
        );
    }
}

#[test]
fn zero_sample_rate_wav_does_not_panic_formant_tracking() {
    let dir = TempDir::new("sr0");
    let path = dir.file("sr0.wav");
    let samples = pcm(&sine(SR, 200, 0.5, 3200));
    std::fs::write(&path, wav_bytes(1, 0, 1, 16, &i16_bytes(&samples))).unwrap();
    let p = path.clone();
    assert!(
        std::panic::catch_unwind(move || formant_track(p, 0.01, 5, 5500.0, None)).is_ok(),
        "formant_track panicked"
    );
    if let Ok(sound) = Sound::load(path) {
        assert!(
            std::panic::catch_unwind(|| sound.formants(0.01, 5, 5500.0, None)).is_ok(),
            "Sound::formants panicked"
        );
    }
}
