//! Parses a TextGrid and writes it again; exits non-zero on failure.
//!
//! Usage: textgrid_echo <in.TextGrid> <out.TextGrid>

use openphon_core::textgrid;

fn main() {
    let mut args = std::env::args().skip(1);
    let input = args.next().expect("usage: textgrid_echo <in> <out>");
    let output = args.next().expect("usage: textgrid_echo <in> <out>");
    let grid = textgrid::parse_file(&input).unwrap();
    textgrid::write_file(&output, &grid).unwrap();
    println!(
        "{} tiers, {:.6}..{:.6} s",
        grid.tiers.len(),
        grid.xmin,
        grid.xmax
    );
}
