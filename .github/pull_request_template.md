## What and why

## Stability checklist
- [ ] Tests added or updated (unit, CLI, or installer)
- [ ] `cargo fmt`, `cargo clippy -- -D warnings`, `cargo test` pass locally
- [ ] Shell changes pass `shellcheck` and `tests/installer_test.sh`
- [ ] No change modifies the system without a snapshot or a dry-run path
- [ ] Docs and CHANGELOG updated if behaviour changed
