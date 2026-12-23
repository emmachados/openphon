//! TextGrid I/O: arbitrary labels and numbers, the short text form, the layout
//! of the long form, malformed input and limits.

use openphon_core::textgrid::{
    Interval, IntervalTier, Point, PointTier, TextGrid, Tier, decode, parse, parse_file,
    write_bytes, write_file, write_long,
};
use proptest::prelude::*;
use proptest::test_runner::RngSeed;

fn config(cases: u32) -> ProptestConfig {
    ProptestConfig {
        cases,
        rng_seed: RngSeed::Fixed(0x0f70_656e_7467_7203),
        failure_persistence: None,
        ..ProptestConfig::default()
    }
}

/// Any unicode text without carriage returns, which reading normalizes.
fn label() -> impl Strategy<Value = String> {
    prop_oneof![
        proptest::string::string_regex("[^\r]{0,12}").unwrap(),
        proptest::string::string_regex("[\"\n =<>\\[\\]:a]{0,12}").unwrap(),
    ]
}

fn finite() -> impl Strategy<Value = f64> {
    prop_oneof![
        any::<f64>().prop_filter("finite", |v| v.is_finite()),
        -1e4..1e4f64,
    ]
}

fn tier() -> impl Strategy<Value = Tier> {
    prop_oneof![
        (
            label(),
            finite(),
            finite(),
            prop::collection::vec((finite(), finite(), label()), 0..4)
        )
            .prop_map(|(name, xmin, xmax, iv)| Tier::Interval(IntervalTier {
                name,
                xmin,
                xmax,
                intervals: iv
                    .into_iter()
                    .map(|(xmin, xmax, text)| Interval { xmin, xmax, text })
                    .collect(),
            })),
        (
            label(),
            finite(),
            finite(),
            prop::collection::vec((finite(), label()), 0..4)
        )
            .prop_map(|(name, xmin, xmax, pts)| Tier::Point(PointTier {
                name,
                xmin,
                xmax,
                points: pts
                    .into_iter()
                    .map(|(time, mark)| Point { time, mark })
                    .collect(),
            })),
    ]
}

fn grid() -> impl Strategy<Value = TextGrid> {
    (finite(), finite(), prop::collection::vec(tier(), 0..4))
        .prop_map(|(xmin, xmax, tiers)| TextGrid { xmin, xmax, tiers })
}

fn quoted(s: &str) -> String {
    format!("\"{}\"", s.replace('"', "\"\""))
}

/// Short text form, from the manual's description: one bare value per line.
fn write_short(g: &TextGrid) -> String {
    let mut o = String::from("File type = \"ooTextFile\"\nObject class = \"TextGrid\"\n\n");
    o += &format!("{}\n{}\n", g.xmin, g.xmax);
    if g.tiers.is_empty() {
        o += "<absent>\n";
        return o;
    }
    o += &format!("<exists>\n{}\n", g.tiers.len());
    for t in &g.tiers {
        match t {
            Tier::Interval(t) => {
                o += &format!(
                    "\"IntervalTier\"\n{}\n{}\n{}\n{}\n",
                    quoted(&t.name),
                    t.xmin,
                    t.xmax,
                    t.intervals.len()
                );
                for iv in &t.intervals {
                    o += &format!("{}\n{}\n{}\n", iv.xmin, iv.xmax, quoted(&iv.text));
                }
            }
            Tier::Point(t) => {
                o += &format!(
                    "\"TextTier\"\n{}\n{}\n{}\n{}\n",
                    quoted(&t.name),
                    t.xmin,
                    t.xmax,
                    t.points.len()
                );
                for p in &t.points {
                    o += &format!("{}\n{}\n", p.time, quoted(&p.mark));
                }
            }
        }
    }
    o
}

fn utf16(text: &str, big_endian: bool) -> Vec<u8> {
    let mut b = if big_endian {
        vec![0xFE, 0xFF]
    } else {
        vec![0xFF, 0xFE]
    };
    for u in text.encode_utf16() {
        b.extend_from_slice(&if big_endian {
            u.to_be_bytes()
        } else {
            u.to_le_bytes()
        });
    }
    b
}

proptest! {
    #![proptest_config(config(256))]

    #[test]
    fn long_form_round_trips_arbitrary_labels_and_numbers(g in grid()) {
        let bytes = write_bytes(&g);
        prop_assert_eq!(&bytes[..3], &[0xEF, 0xBB, 0xBF]);
        prop_assert_eq!(parse(&bytes).unwrap(), g);
    }

    #[test]
    fn short_form_reads_the_same_grid(g in grid()) {
        prop_assert_eq!(parse(write_short(&g).as_bytes()).unwrap(), g);
    }

    #[test]
    fn utf16_files_read_like_utf8(g in grid(), big_endian in any::<bool>()) {
        prop_assert_eq!(parse(&utf16(&write_long(&g), big_endian)).unwrap(), g);
    }

    #[test]
    fn arbitrary_bytes_never_panic(bytes in prop::collection::vec(any::<u8>(), 0..300)) {
        let _ = parse(&bytes);
    }

    #[test]
    fn damaged_files_never_panic(
        g in grid(),
        edits in prop::collection::vec((any::<prop::sample::Index>(), any::<u8>(), 0u8..4), 1..6),
        short in any::<bool>(),
    ) {
        let text = if short { write_short(&g) } else { write_long(&g) };
        let mut bytes = text.into_bytes();
        for (at, byte, kind) in edits {
            if bytes.is_empty() {
                break;
            }
            let i = at.index(bytes.len());
            match kind {
                0 => bytes[i] = byte,
                1 => {
                    bytes.remove(i);
                }
                2 => bytes.truncate(i),
                _ => bytes.insert(i, byte),
            }
        }
        let _ = parse(&bytes);
    }
}

fn sample() -> TextGrid {
    TextGrid {
        xmin: 0.0,
        xmax: 2.5,
        tiers: vec![
            Tier::Interval(IntervalTier {
                name: "words".into(),
                xmin: 0.0,
                xmax: 2.5,
                intervals: vec![
                    Interval {
                        xmin: 0.0,
                        xmax: 1.0,
                        text: "hola".into(),
                    },
                    Interval {
                        xmin: 1.0,
                        xmax: 2.5,
                        text: "di \"sí\"".into(),
                    },
                ],
            }),
            Tier::Point(PointTier {
                name: "tones".into(),
                xmin: 0.0,
                xmax: 2.5,
                points: vec![Point {
                    time: 1.25,
                    mark: "H*".into(),
                }],
            }),
        ],
    }
}

#[test]
fn long_form_layout_follows_the_praat_manual() {
    // The manual's long text format. Readers ignore the indentation width.
    let expected = "File type = \"ooTextFile\"
Object class = \"TextGrid\"

xmin = 0
xmax = 2.5
tiers? <exists>
size = 2
item []:
    item [1]:
        class = \"IntervalTier\"
        name = \"words\"
        xmin = 0
        xmax = 2.5
        intervals: size = 2
        intervals [1]:
            xmin = 0
            xmax = 1
            text = \"hola\"
        intervals [2]:
            xmin = 1
            xmax = 2.5
            text = \"di \"\"sí\"\"\"
    item [2]:
        class = \"TextTier\"
        name = \"tones\"
        xmin = 0
        xmax = 2.5
        points: size = 1
        points [1]:
            number = 1.25
            mark = \"H*\"
";
    assert_eq!(write_long(&sample()), expected);
    let empty = TextGrid {
        xmin: 0.0,
        xmax: 1.0,
        tiers: vec![],
    };
    assert_eq!(
        write_long(&empty),
        "File type = \"ooTextFile\"\nObject class = \"TextGrid\"\n\nxmin = 0\nxmax = 1\ntiers? <absent>\n"
    );
}

#[test]
fn tier_name_reports_both_kinds() {
    let g = sample();
    let names: Vec<&str> = g.tiers.iter().map(Tier::name).collect();
    assert_eq!(names, ["words", "tones"]);
}

fn short_header(n_tiers: usize) -> String {
    format!(
        "File type = \"ooTextFile\"\nObject class = \"TextGrid\"\n\n0\n1\n<exists>\n{n_tiers}\n"
    )
}

#[test]
fn tier_count_limit_is_ten_thousand() {
    let tier = "\"IntervalTier\"\n\"\"\n0\n1\n0\n";
    let at_limit = short_header(10_000) + &tier.repeat(10_000);
    assert_eq!(parse(at_limit.as_bytes()).unwrap().tiers.len(), 10_000);
    let over = short_header(10_001) + &tier.repeat(10_001);
    let e = parse(over.as_bytes()).unwrap_err();
    assert!(e.message.contains("implausible tier count"), "{e}");
}

#[test]
fn entry_count_above_ten_million_is_rejected() {
    let text = short_header(1) + "\"IntervalTier\"\n\"w\"\n0\n1\n10000001\n";
    let e = parse(text.as_bytes()).unwrap_err();
    assert!(e.message.contains("implausible entry count"), "{e}");
}

#[test]
fn malformed_files_give_specific_errors() {
    let msg = |bytes: &[u8]| parse(bytes).unwrap_err().to_string();
    let head = "File type = \"ooTextFile\"\nObject class = \"TextGrid\"\n\n";
    assert!(msg(b"").contains("not an ooTextFile"));
    assert!(
        msg(b"File type = \"ooTextFile\"\nObject class = \"Pitch 1\"\n").contains("not a TextGrid")
    );
    assert!(msg(head.as_bytes()).contains("truncated file"));
    assert!(msg(format!("{head}0\n1\n<maybe>\n").as_bytes()).contains("expected tiers flag"));
    assert!(
        msg(format!("{head}xmin = 0\nxmax = 1\ntiers? none\n").as_bytes())
            .contains("missing tiers flag")
    );
    assert!(msg(format!("{head}xmin = zero\n").as_bytes()).contains("expected number"));
    assert!(msg(format!("{head}zero\n").as_bytes()).contains("expected number"));
    let unknown = short_header(1) + "\"PitchTier\"\n\"p\"\n0\n1\n0\n";
    assert!(msg(unknown.as_bytes()).contains("unknown tier class: PitchTier"));
    let unquoted = short_header(1) + "IntervalTier\n";
    assert!(msg(unquoted.as_bytes()).contains("expected quoted string"));
    let open = short_header(1) + "\"IntervalTier\"\n\"never closed\n";
    assert!(msg(open.as_bytes()).contains("unterminated string"));
    let short_tiers = short_header(2) + "\"IntervalTier\"\n\"w\"\n0\n1\n0\n";
    assert!(msg(short_tiers.as_bytes()).contains("unexpected end of file"));
    let long_cut = format!("{head}xmin = 0\nxmax = 1\ntiers? <exists>\nsize = 1\nitem []:\n");
    assert!(msg(long_cut.as_bytes()).contains("unexpected end of file"));
    assert!(msg(&[0xFF, 0xFE, 0x00, 0xD8]).contains("invalid UTF-16LE"));
    assert!(msg(&[0xFE, 0xFF, 0xD8, 0x00]).contains("invalid UTF-16BE"));
    assert!(msg(b"garbage").starts_with("TextGrid parse error: "));
}

#[test]
fn decode_handles_boms_and_legacy_single_byte_text() {
    assert_eq!(decode(&[0xEF, 0xBB, 0xBF, b'a']).unwrap(), "a");
    assert_eq!(decode(b"plain").unwrap(), "plain");
    // Not UTF-8: read as ISO-8859-1, one char per byte.
    assert_eq!(
        decode(&[b's', 0xED, b'l', 0xE1, b'b', b'a']).unwrap(),
        "s\u{ed}l\u{e1}ba"
    );
    assert_eq!(decode(&utf16("ñ€", false)).unwrap(), "ñ€");
    assert_eq!(decode(&utf16("ñ€", true)).unwrap(), "ñ€");
}

#[test]
fn files_round_trip_and_errors_name_the_path() {
    let dir = std::env::temp_dir().join(format!("openphon_textgrid_props_{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("grid.TextGrid");
    let path = path.to_str().unwrap();
    write_file(path, &sample()).unwrap();
    assert_eq!(parse_file(path).unwrap(), sample());
    std::fs::write(path, b"garbage").unwrap();
    let e = parse_file(path).unwrap_err();
    assert!(
        e.starts_with(path) && e.contains("not an ooTextFile"),
        "{e}"
    );
    std::fs::remove_file(path).ok();
    let missing = dir.join("missing.TextGrid");
    let e = parse_file(missing.to_str().unwrap()).unwrap_err();
    assert!(e.contains("missing.TextGrid"), "{e}");
    let e = write_file(
        dir.join("no_such_dir/x.TextGrid").to_str().unwrap(),
        &sample(),
    )
    .unwrap_err();
    assert!(e.contains("x.TextGrid"), "{e}");
    std::fs::remove_dir(&dir).ok();
}
