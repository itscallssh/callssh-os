# Architecture

## Layers

```
 5  Apps            settings app, theme & plugin store              (phase 5–6)
 4  callssh-shell   Quickshell/QML: bar, notifications, OSD, palette (phase 3)
 3  callsshd        Rust core daemon, D-Bus API                      (phase 2)
 2  callssh CLI     doctor, config, update, rollback, apply          (phase 0–2)
 1  callssh repo    signed pacman repo with pinned, tested versions  (phase 1)
 0  Arch Linux      btrfs root + snapper, UEFI                       (phase 1)
```

Each layer depends only on layers below it. A failure in a higher layer must
never prevent a lower layer from working: if the shell crashes, the CLI still
rolls back; if the daemon is down, the compositor still runs.

## Workspace layout

```
crates/
  callssh-config   system.toml model, parser, validator (no I/O beyond reading)
  callssh-doctor   read-only health checks against an injectable Host
  callssh-theme    theme tokens + WCAG contrast checks for shipped themes
  callssh-cli      the `callssh` binary; thin glue over the libraries
installer/         bash installer: preflight, resumable steps, package lists
config/            shipped example config (tested to be valid)
docs/              vision, architecture, ADRs, specs
tests/             installer tests (Rust tests live next to each crate)
```

## Key design decisions

Recorded as ADRs in [docs/adr](adr/):

- [0001](adr/0001-arch-linux-base.md) Arch Linux as the base
- [0002](adr/0002-rust-core.md) Rust for the core and CLI
- [0003](adr/0003-single-config-file.md) One validated TOML file describes the machine
- [0004](adr/0004-own-package-repo.md) Our own pacman repo with release channels
- [0005](adr/0005-hardware-scope.md) Intel/AMD only until 1.0-beta
- [0006](adr/0006-snapshot-before-change.md) Snapshot before every system change

Visual language: [DESIGN.md](DESIGN.md).

## Safe update flow (phase 1)

```
callssh update
  1. doctor preflight (abort on FAIL)
  2. snapper pre-snapshot "callssh update <from> -> <to>"
  3. pacman -Syu against the callssh channel only
  4. post-update health check (services, compositor starts, shell loads)
  5. pass  -> post-snapshot, prune to keep_snapshots
     fail  -> automatic rollback to the pre-snapshot, report what failed
```

## Config apply flow (phase 2)

```
system.toml --parse--> SystemConfig --validate--> Diagnostics
                              |
                              v
                     plan (pure function): list of file writes and commands
                              |
           --dry-run: print plan        apply: snapshot, write atomically, reload
```

The planner is a pure function from config to actions, so it is fully unit
tested without touching a machine. Generated files carry a header saying they
are managed by callssh; hand edits are detected and reported, never silently
overwritten.

## Error handling rules

- Libraries return typed errors (`thiserror`); only the CLI turns them into
  messages and exit codes.
- No `unwrap` in non-test code (enforced by clippy `deny`).
- Validation reports every problem at once, never just the first.
- Every file write is atomic (temp file, fsync, rename, fsync dir).

## Performance budgets (enforced from phase 3)

| Metric | Budget |
|---|---|
| Palette open-to-visible | < 50 ms |
| Shell idle RSS | < 150 MB |
| `callssh doctor` | < 200 ms |
| Login to usable desktop | < 3 s on a 2018 laptop with SSD |
