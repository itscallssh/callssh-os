# Contributing

Thank you for helping. The project's first principle is stability, so the
bar for changes is high and explicit.

## Before you code
- Open an issue for anything bigger than a bug fix. Proposals must answer:
  *what could this break, and how is it rolled back?*
- Architecture changes need an ADR in `docs/adr/`.

## Local checks (CI runs the same)
```sh
cargo fmt --all --check
cargo clippy --all-targets -- -D warnings
cargo test --all
shellcheck -x -P installer installer/install.sh installer/lib/*.sh
bash tests/installer_test.sh
```

## Rules
- No `unwrap()` outside tests; no `unsafe`.
- Library crates return typed errors; only the CLI prints and exits.
- Anything that changes the system must have a dry-run path and run after a
  snapshot.
- Every file write is atomic.
- New behaviour comes with tests; bug fixes come with a regression test.
- Commits follow [Conventional Commits](https://www.conventionalcommits.org):
  `feat(config): …`, `fix(doctor): …`.
- Update `CHANGELOG.md` under *Unreleased*.

## Code of conduct
See [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
