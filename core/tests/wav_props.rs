//! WAV reader and writer against an independent encoder written from the
//! RIFF/WAVE layout.

use openphon_core::wav::{WavData, WavError, write_wav_16};
use proptest::prelude::*;
use proptest::test_runner::RngSeed;
use std::sync::atomic::{AtomicUsize, Ordering};

fn config(cases: u32) -> ProptestConfig {
    ProptestConfig {
        cases,
        rng_seed: RngSeed::Fixed(0x0f70_656e_7761_7601),
        failure_persistence: None,
        ..ProptestConfig::default()
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum Format {
    Pcm16,
    Pcm24,
    Pcm32,
    Float32,
}

impl Format {
    fn tag(self) -> u16 {
        if self == Format::Float32 { 3 } else { 1 }
    }

    fn bits(self) -> u16 {
        match self {
            Format::Pcm16 => 16,
            Format::Pcm24 => 24,
            Format::Pcm32 | Format::Float32 => 32,
        }
    }

    /// Full-scale divisor of the integer formats: 2^(bits - 1).
    fn full_scale(self) -> f64 {
        (1u64 << (self.bits() - 1)) as f64
    }
}

/// fmt payload: 16 bytes, or 40 bytes in WAVE_FORMAT_EXTENSIBLE form with
/// the real tag in the first two bytes of the SubFormat GUID.
fn fmt_payload(format: Format, channels: u16, rate: u32, extensible: bool) -> Vec<u8> {
    let bytes = format.bits() as u32 / 8;
    let tag = if extensible { 0xFFFE } else { format.tag() };
    let mut p = Vec::new();
    p.extend_from_slice(&tag.to_le_bytes());
    p.extend_from_slice(&channels.to_le_bytes());
    p.extend_from_slice(&rate.to_le_bytes());
    p.extend_from_slice(&(rate.wrapping_mul(channels as u32 * bytes)).to_le_bytes());
    p.extend_from_slice(&(channels.wrapping_mul(bytes as u16)).to_le_bytes());
    p.extend_from_slice(&format.bits().to_le_bytes());
    if extensible {
        p.extend_from_slice(&22u16.to_le_bytes());
        p.extend_from_slice(&format.bits().to_le_bytes());
        p.extend_from_slice(&0u32.to_le_bytes());
        p.extend_from_slice(&format.tag().to_le_bytes());
        p.extend_from_slice(&[
            0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71,
        ]);
    }
    p
}

/// One RIFF chunk with its pad byte when the payload length is odd.
fn chunk(id: &[u8; 4], payload: &[u8]) -> Vec<u8> {
    let mut c = Vec::new();
    c.extend_from_slice(id);
    c.extend_from_slice(&(payload.len() as u32).to_le_bytes());
    c.extend_from_slice(payload);
    if payload.len() % 2 == 1 {
        c.push(0);
    }
    c
}

fn riff(chunks: &[Vec<u8>]) -> Vec<u8> {
    let body: Vec<u8> = chunks.concat();
    let mut b = Vec::new();
    b.extend_from_slice(b"RIFF");
    b.extend_from_slice(&((4 + body.len()) as u32).to_le_bytes());
    b.extend_from_slice(b"WAVE");
    b.extend_from_slice(&body);
    b
}

/// Interleaved little-endian sample bytes and the expected mono mixdown.
/// Integer values are given in the format's own range; float values as f32.
fn encode(format: Format, frames: &[Vec<i64>], floats: &[Vec<f32>]) -> (Vec<u8>, Vec<f64>) {
    let mut data = Vec::new();
    let mut mono = Vec::new();
    if format == Format::Float32 {
        for frame in floats {
            for v in frame {
                data.extend_from_slice(&v.to_le_bytes());
            }
            mono.push(frame.iter().map(|&v| v as f64).sum::<f64>() / frame.len() as f64);
        }
    } else {
        let n_bytes = format.bits() as usize / 8;
        for frame in frames {
            for &v in frame {
                data.extend_from_slice(&v.to_le_bytes()[..n_bytes]);
            }
            let sum: f64 = frame.iter().map(|&v| v as f64 / format.full_scale()).sum();
            mono.push(sum / frame.len() as f64);
        }
    }
    (data, mono)
}

fn format_strategy() -> impl Strategy<Value = Format> {
    prop_oneof![
        Just(Format::Pcm16),
        Just(Format::Pcm24),
        Just(Format::Pcm32),
        Just(Format::Float32),
    ]
}

/// Sample rates: the common ones plus arbitrary values.
fn rate_strategy() -> impl Strategy<Value = u32> {
    prop_oneof![
        prop::sample::select(vec![
            8000u32, 11025, 16000, 22050, 44100, 48000, 96000, 192000
        ]),
        1u32..=768_000,
    ]
}

struct Case {
    format: Format,
    channels: u16,
    rate: u32,
    extensible: bool,
    ints: Vec<Vec<i64>>,
    floats: Vec<Vec<f32>>,
    junk: Vec<([u8; 4], Vec<u8>)>,
}

impl std::fmt::Debug for Case {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "{:?} ch={} rate={} ext={} frames={} junk={:?}",
            self.format,
            self.channels,
            self.rate,
            self.extensible,
            self.ints.len().max(self.floats.len()),
            self.junk
                .iter()
                .map(|(id, p)| (id, p.len()))
                .collect::<Vec<_>>()
        )
    }
}

fn case_strategy() -> impl Strategy<Value = Case> {
    (
        format_strategy(),
        1u16..=8,
        rate_strategy(),
        any::<bool>(),
        0usize..48,
    )
        .prop_flat_map(|(format, channels, rate, extensible, n)| {
            let max = (1i64 << (format.bits() - 1)) - 1;
            let ints =
                prop::collection::vec(prop::collection::vec(-max - 1..=max, channels as usize), n);
            let floats =
                prop::collection::vec(prop::collection::vec(-2.0f32..2.0, channels as usize), n);
            let junk_id =
                prop::sample::select(vec![*b"LIST", *b"bext", *b"JUNK", *b"fact", *b"cue "]);
            let junk =
                prop::collection::vec((junk_id, prop::collection::vec(any::<u8>(), 0..13)), 0..3);
            (
                Just(format),
                Just(channels),
                Just(rate),
                Just(extensible),
                ints,
                floats,
                junk,
            )
        })
        .prop_map(
            |(format, channels, rate, extensible, ints, floats, junk)| Case {
                format,
                channels,
                rate,
                extensible,
                ints,
                floats,
                junk,
            },
        )
}

proptest! {
    #![proptest_config(config(256))]

    #[test]
    fn every_supported_format_round_trips_through_the_reader(case in case_strategy()) {
        let (data, mono) = encode(case.format, &case.ints, &case.floats);
        let mut chunks = Vec::new();
        // Unknown chunks (odd sizes included) before fmt and between fmt and data.
        let split = case.junk.len() / 2;
        for (id, payload) in &case.junk[..split] {
            chunks.push(chunk(id, payload));
        }
        chunks.push(chunk(
            b"fmt ",
            &fmt_payload(case.format, case.channels, case.rate, case.extensible),
        ));
        for (id, payload) in &case.junk[split..] {
            chunks.push(chunk(id, payload));
        }
        chunks.push(chunk(b"data", &data));
        let w = WavData::parse(&riff(&chunks)).unwrap();
        prop_assert_eq!(w.sample_rate, case.rate);
        prop_assert_eq!(w.channels, case.channels);
        prop_assert_eq!(w.samples.len(), mono.len());
        for (i, (got, want)) in w.samples.iter().zip(&mono).enumerate() {
            prop_assert!((got - want).abs() <= 1e-12, "frame {}: {} vs {}", i, got, want);
        }
        let expected_duration = mono.len() as f64 / case.rate as f64;
        prop_assert!((w.duration_s() - expected_duration).abs() <= 1e-15);
    }

    #[test]
    fn integer_pcm_decodes_inside_full_scale(case in case_strategy()) {
        prop_assume!(case.format != Format::Float32);
        let (data, _) = encode(case.format, &case.ints, &case.floats);
        let bytes = riff(&[
            chunk(b"fmt ", &fmt_payload(case.format, case.channels, case.rate, case.extensible)),
            chunk(b"data", &data),
        ]);
        let w = WavData::parse(&bytes).unwrap();
        // The most negative code is -1.0, the largest one step below 1.0.
        let step = 1.0 / case.format.full_scale();
        prop_assert!(w.samples.iter().all(|&s| (-1.0..=1.0 - step).contains(&s)));
    }

    #[test]
    fn arbitrary_bytes_never_panic(bytes in prop::collection::vec(any::<u8>(), 0..400)) {
        let _ = WavData::parse(&bytes);
    }

    #[test]
    fn arbitrary_chunk_streams_never_panic(
        chunks in prop::collection::vec(
            (
                prop::sample::select(vec![*b"fmt ", *b"data", *b"LIST", *b"\0\0\0\0"]),
                any::<u32>(),
                prop::collection::vec(any::<u8>(), 0..64),
                any::<bool>(),
            ),
            0..5,
        )
    ) {
        // Declared sizes may disagree with the payloads, as in damaged files.
        let mut b = b"RIFF\0\0\0\0WAVE".to_vec();
        for (id, declared, payload, honest) in &chunks {
            b.extend_from_slice(id);
            let size = if *honest { payload.len() as u32 } else { *declared };
            b.extend_from_slice(&size.to_le_bytes());
            b.extend_from_slice(payload);
        }
        if let Ok(w) = WavData::parse(&b) {
            prop_assert!(w.channels > 0);
        }
    }

    #[test]
    fn valid_header_with_random_fmt_fields_never_panics(
        tag in prop::sample::select(vec![1u16, 3, 0xFFFE, 0, 2, 85]),
        channels in any::<u16>(),
        rate in any::<u32>(),
        bits in prop::sample::select(vec![0u16, 1, 8, 16, 20, 24, 32, 64, 0xFFFF]),
        data in prop::collection::vec(any::<u8>(), 0..300),
    ) {
        let mut p = Vec::new();
        p.extend_from_slice(&tag.to_le_bytes());
        p.extend_from_slice(&channels.to_le_bytes());
        p.extend_from_slice(&rate.to_le_bytes());
        p.extend_from_slice(&[0; 6]);
        p.extend_from_slice(&bits.to_le_bytes());
        let _ = WavData::parse(&riff(&[chunk(b"fmt ", &p), chunk(b"data", &data)]));
    }
}

static FILE_COUNTER: AtomicUsize = AtomicUsize::new(0);

/// A fresh file path in the system temp dir; callers remove the file.
fn temp_wav() -> std::path::PathBuf {
    std::env::temp_dir().join(format!(
        "openphon_wav_props_{}_{}.wav",
        std::process::id(),
        FILE_COUNTER.fetch_add(1, Ordering::Relaxed)
    ))
}

fn u16_at(b: &[u8], at: usize) -> u16 {
    u16::from_le_bytes([b[at], b[at + 1]])
}

fn u32_at(b: &[u8], at: usize) -> u32 {
    u32::from_le_bytes([b[at], b[at + 1], b[at + 2], b[at + 3]])
}

proptest! {
    #![proptest_config(config(64))]

    #[test]
    fn write_wav_16_header_and_round_trip(
        samples in prop::collection::vec(-2.0f64..2.0, 0..300),
        rate in 1u32..=384_000,
    ) {
        let path = temp_wav();
        let path_str = path.to_str().unwrap();
        write_wav_16(path_str, &samples, rate).unwrap();
        let bytes = std::fs::read(&path).unwrap();
        let w = WavData::from_file(path_str).unwrap();
        std::fs::remove_file(&path).ok();

        // Canonical 44-byte PCM header (RIFF/WAVE, 16-byte fmt, then data).
        let data_len = 2 * samples.len() as u32;
        prop_assert_eq!(bytes.len(), 44 + 2 * samples.len());
        prop_assert_eq!(&bytes[0..4], b"RIFF");
        prop_assert_eq!(u32_at(&bytes, 4), 36 + data_len);
        prop_assert_eq!(&bytes[8..16], b"WAVEfmt ");
        prop_assert_eq!(u32_at(&bytes, 16), 16);
        prop_assert_eq!(u16_at(&bytes, 20), 1);
        prop_assert_eq!(u16_at(&bytes, 22), 1);
        prop_assert_eq!(u32_at(&bytes, 24), rate);
        prop_assert_eq!(u32_at(&bytes, 28), 2 * rate);
        prop_assert_eq!(u16_at(&bytes, 32), 2);
        prop_assert_eq!(u16_at(&bytes, 34), 16);
        prop_assert_eq!(&bytes[36..40], b"data");
        prop_assert_eq!(u32_at(&bytes, 40), data_len);

        prop_assert_eq!(w.sample_rate, rate);
        prop_assert_eq!(w.channels, 1);
        prop_assert_eq!(w.samples.len(), samples.len());
        // Clamped to -32768..=32767 over 32768, then rounded by at most half a
        // step.
        let bound = 0.5 / 32768.0 + 1e-12;
        for (got, s) in w.samples.iter().zip(&samples) {
            let want = s.clamp(-1.0, 32767.0 / 32768.0);
            prop_assert!((got - want).abs() <= bound, "{} -> {}", s, got);
        }
    }

    #[test]
    fn write_wav_16_reproduces_16_bit_codes_exactly(
        codes in prop::collection::vec(any::<i16>(), 0..300),
    ) {
        let input = riff(&[chunk(b"fmt ", &pcm16_fmt(1, 16000)), chunk(b"data", &pcm16_data(&codes))]);
        let path = temp_wav();
        let path_str = path.to_str().unwrap();
        write_wav_16(path_str, &WavData::parse(&input).unwrap().samples, 16000).unwrap();
        let bytes = std::fs::read(&path).unwrap();
        std::fs::remove_file(&path).ok();
        prop_assert_eq!(&bytes[44..], &pcm16_data(&codes)[..]);
    }
}

fn pcm16_fmt(channels: u16, rate: u32) -> Vec<u8> {
    fmt_payload(Format::Pcm16, channels, rate, false)
}

fn pcm16_data(values: &[i16]) -> Vec<u8> {
    values.iter().flat_map(|v| v.to_le_bytes()).collect()
}

#[test]
fn odd_sized_chunk_is_skipped_with_its_pad() {
    let mut chunks = vec![chunk(b"fmt ", &pcm16_fmt(1, 16000))];
    chunks.push(chunk(b"LIST", &[1, 2, 3])); // 3 bytes + pad
    chunks.push(chunk(b"data", &pcm16_data(&[8192, -8192])));
    let w = WavData::parse(&riff(&chunks)).unwrap();
    assert_eq!(w.samples, vec![0.25, -0.25]);
}

#[test]
fn empty_data_chunk_is_an_empty_recording() {
    let bytes = riff(&[chunk(b"fmt ", &pcm16_fmt(1, 44100)), chunk(b"data", &[])]);
    let w = WavData::parse(&bytes).unwrap();
    assert!(w.samples.is_empty());
    assert_eq!(w.duration_s(), 0.0);
}

#[test]
fn first_data_chunk_wins() {
    let bytes = riff(&[
        chunk(b"fmt ", &pcm16_fmt(1, 44100)),
        chunk(b"data", &pcm16_data(&[16384])),
        chunk(b"data", &pcm16_data(&[-16384, -16384])),
    ]);
    assert_eq!(WavData::parse(&bytes).unwrap().samples, vec![0.5]);
}

#[test]
fn partial_trailing_frame_is_dropped() {
    // Stereo 16-bit: 4 bytes per frame; 7 bytes hold one whole frame.
    let mut data = pcm16_data(&[16384, 0]);
    data.extend_from_slice(&[1, 2, 3]);
    let bytes = riff(&[chunk(b"fmt ", &pcm16_fmt(2, 8000)), chunk(b"data", &data)]);
    assert_eq!(WavData::parse(&bytes).unwrap().samples, vec![0.25]);
}

#[test]
fn long_pcm_fmt_chunk_is_not_extensible() {
    // Only tag 0xFFFE carries a SubFormat GUID: here bytes 24..26 are no tag.
    let mut p = pcm16_fmt(1, 48000);
    p.extend_from_slice(&22u16.to_le_bytes());
    p.extend_from_slice(&[0; 6]);
    p.extend_from_slice(&3u16.to_le_bytes()); // would mean float if read as SubFormat
    p.extend_from_slice(&[0; 14]);
    assert_eq!(p.len(), 40);
    let bytes = riff(&[
        chunk(b"fmt ", &p),
        chunk(b"data", &pcm16_data(&[16384, -16384])),
    ]);
    assert_eq!(WavData::parse(&bytes).unwrap().samples, vec![0.5, -0.5]);
}

#[test]
fn extensible_sub_format_needs_the_guid_bytes() {
    let mut short = fmt_payload(Format::Pcm16, 1, 48000, true);
    // 26 bytes still hold the first two GUID bytes (the sub-format tag).
    short.truncate(26);
    let ok = riff(&[
        chunk(b"fmt ", &short),
        chunk(b"data", &pcm16_data(&[16384])),
    ]);
    assert_eq!(WavData::parse(&ok).unwrap().samples, vec![0.5]);
    // 24 bytes do not: the tag stays 0xFFFE, which is not a sample format.
    short.truncate(24);
    let bad = riff(&[
        chunk(b"fmt ", &short),
        chunk(b"data", &pcm16_data(&[16384])),
    ]);
    assert_eq!(
        WavData::parse(&bad).unwrap_err(),
        WavError::UnsupportedFormat(0xFFFE)
    );
}

#[test]
fn extensible_float_is_decoded_as_float() {
    let data: Vec<u8> = [0.75f32, -1.25]
        .iter()
        .flat_map(|v| v.to_le_bytes())
        .collect();
    let bytes = riff(&[
        chunk(b"fmt ", &fmt_payload(Format::Float32, 1, 96000, true)),
        chunk(b"data", &data),
    ]);
    assert_eq!(WavData::parse(&bytes).unwrap().samples, vec![0.75, -1.25]);
}

#[test]
fn header_errors_are_specific() {
    let data = chunk(b"data", &pcm16_data(&[0]));
    assert_eq!(WavData::parse(b"RIFF").unwrap_err(), WavError::NotRiffWave);
    // The bare 12-byte RIFF/WAVE header is a WAVE file with no chunks.
    assert_eq!(
        WavData::parse(b"RIFF\0\0\0\0WAVE").unwrap_err(),
        WavError::NoFmtChunk
    );
    assert_eq!(
        WavData::parse(b"RIFF\0\0\0\0WAVX").unwrap_err(),
        WavError::NotRiffWave
    );
    assert_eq!(
        WavData::parse(b"RIFX\0\0\0\0WAVE").unwrap_err(),
        WavError::NotRiffWave
    );
    assert_eq!(
        WavData::parse(&riff(&[data.clone()])).unwrap_err(),
        WavError::NoFmtChunk
    );
    // A 14-byte (WAVEFORMAT) fmt chunk has no bits-per-sample field.
    let short_fmt = chunk(b"fmt ", &pcm16_fmt(1, 8000)[..14]);
    assert_eq!(
        WavData::parse(&riff(&[short_fmt, data.clone()])).unwrap_err(),
        WavError::NoFmtChunk
    );
    assert_eq!(
        WavData::parse(&riff(&[chunk(b"fmt ", &pcm16_fmt(1, 8000))])).unwrap_err(),
        WavError::NoDataChunk
    );
    assert_eq!(
        WavData::parse(&riff(&[chunk(b"fmt ", &pcm16_fmt(0, 8000)), data.clone()])).unwrap_err(),
        WavError::ZeroChannels
    );
    let mut float16 = pcm16_fmt(1, 8000);
    float16[0] = 3;
    assert_eq!(
        WavData::parse(&riff(&[chunk(b"fmt ", &float16), data.clone()])).unwrap_err(),
        WavError::UnsupportedBitDepth(16)
    );
    let mut alaw = pcm16_fmt(1, 8000);
    alaw[0] = 6;
    assert_eq!(
        WavData::parse(&riff(&[chunk(b"fmt ", &alaw), data])).unwrap_err(),
        WavError::UnsupportedFormat(6)
    );
}

#[test]
fn error_messages_name_the_offending_value() {
    let cases = [
        (WavError::NotRiffWave, "RIFF"),
        (WavError::NoFmtChunk, "fmt"),
        (WavError::NoDataChunk, "data"),
        (WavError::UnsupportedFormat(85), "85"),
        (WavError::UnsupportedBitDepth(12), "12"),
        (WavError::ZeroChannels, "zero channels"),
        (
            WavError::TooLong {
                minutes: 61,
                limit_minutes: 34,
            },
            "~34 min",
        ),
    ];
    for (e, needle) in cases {
        let msg = e.to_string();
        assert!(msg.contains(needle), "{e:?}: {msg}");
    }
}

#[test]
fn fmt_bytes_without_a_data_chunk_are_samples() {
    // Without a nested data chunk, a payload starting with "fmt " is sample
    // data.
    let payload = b"fmt \x04\0\0\0".to_vec();
    let bytes = riff(&[
        chunk(b"fmt ", &pcm16_fmt(1, 8000)),
        chunk(b"data", &payload),
    ]);
    let w = WavData::parse(&bytes).unwrap();
    let expect: Vec<f64> = payload
        .chunks_exact(2)
        .map(|c| i16::from_le_bytes([c[0], c[1]]) as f64 / 32768.0)
        .collect();
    assert_eq!(w.samples, expect);
}

#[test]
fn from_file_reports_the_path_on_failure() {
    let missing = std::env::temp_dir().join("openphon_wav_props_missing_file.wav");
    let err = WavData::from_file(missing.to_str().unwrap()).unwrap_err();
    assert!(err.contains("openphon_wav_props_missing_file.wav"), "{err}");
    let garbage = temp_wav();
    std::fs::write(&garbage, b"not a wav").unwrap();
    let err = WavData::from_file(garbage.to_str().unwrap()).unwrap_err();
    std::fs::remove_file(&garbage).ok();
    assert!(err.contains("not a RIFF/WAVE file"), "{err}");
}
