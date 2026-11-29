# 0002. Rust for the core and CLI

- Status: accepted
- Date: 2026-11-27

## Context
The core daemon and CLI run with elevated trust and must not crash. We want
strong typing for the config schema, good D-Bus support (zbus), and a single
static-ish binary.

## Decision
Write `simurvand` and `simurvan` in Rust, edition 2024, MSRV 1.88.
`unsafe` is forbidden; `unwrap` is denied outside tests.

## Consequences
- Contributors need Rust; the shell stays in QML so UI work does not.
- Bash is limited to the installer, which must run before Rust is available.
