# Contributing to openphon

Bug reports, differences in measurements and code changes are welcome as
[GitHub issues](https://github.com/emmachados/openphon/issues) and pull
requests. Contributions are accepted under the Apache-2.0 licence of the
repository.

## Reporting a problem

Use the issue forms. To report a difference in a measurement, give the
openphon version, the analysis settings, the Praat version and settings, and
the values from both programs. The `.metadata.json` file exported with the
measurements contains the openphon version and settings.

Attach audio only if you have the right to publish it. A synthetic signal
that shows the problem is better than the speech of a participant.

## Building and testing

The [application README](app/README.md) describes the toolchain and the
generated files, including the texts in English and Spanish. Before sending
a change, run the tests of the code it affects:

```sh
cargo test --release --manifest-path core/Cargo.toml
cargo test --locked --manifest-path cli/Cargo.toml
cargo test --locked --manifest-path app/rust/Cargo.toml
cd app && flutter analyze --no-pub && flutter test --no-pub
```

CI runs the tests of the folders that a push or a pull request changes.

## Changes to the analysis core

The code in `core/` is written from published descriptions of the algorithms
and documented default values. Do not read, port or paraphrase the source
code of Praat. Cite in the module documentation the publication that an
algorithm comes from.

A change that can alter a measurement must pass the validation in
[validation/README.md](validation/README.md), which CI runs on changes to
`core/`, `cli/` and `validation/`. Do not change a threshold to make a check
pass. Tune parameters only on the calibration subset of the public
recordings (`validation/partition_public.json`). Score the evaluation subset
once, with the chosen value, and report the result whatever it is.

Record the calibration in [docs/VALIDATION.md](docs/VALIDATION.md). In the
code, a short comment beside the parameter gives its source.

## Data

Recordings of research participants never enter the repository, its history
or an issue. `validation/fetch_public.py` downloads the public recordings,
and the files computed from each frame stay on your computer.

## Line endings

Some files have CRLF line endings and others LF. Keep those of the file you
edit, so that the diff shows only your change.
