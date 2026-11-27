# callssh CLI

## Exit codes (stable interface)

| Code | Meaning |
|---|---|
| 0 | success (warnings allowed) |
| 1 | a check or validation failed; nothing was changed |
| 2 | usage error |
| 3 | I/O error (missing file, permission) |

## Commands

| Command | Since | Changes the system? |
|---|---|---|
| `callssh doctor` | 0.0.1 | never |
| `callssh config path [--file F]` | 0.0.1 | never |
| `callssh config check [--file F]` | 0.0.1 | never |
| `callssh config init [--file F] [--force]` | 0.0.1 | writes the config file only; atomic; `--force` keeps `.bak` |
| `callssh theme list` | Unreleased | never |
| `callssh theme check` | Unreleased | never; exit 1 if a built-in theme fails WCAG AA |
| `callssh theme render <hyprland\|foot\|fuzzel\|mako\|hyprlock\|quickshell> [--theme T] [--output F]` | Unreleased | writes F only; atomic, no backup (generated file) |
| `callssh status [--watch] [--interval S] [--helper-interval S]` | Unreleased | never; JSON. `--watch` reads files every `S` (2) seconds and starts helper programs only every `--helper-interval` (30) seconds |
| `callssh wifi <list [--rescan]\|connect SSID [--password-stdin]\|disconnect\|forget SSID\|on\|off>` | Unreleased | yes; a password only ever on stdin |
| `callssh brightness <N\|+N\|-N>`, `--dim N`, `--restore` | Unreleased | yes; one backlight device (firmware > platform > raw), never below 5% |
| `callssh power-profile <power-saver\|balanced\|performance>` | Unreleased | yes |
| `callssh dnd <on\|off>`, `callssh night-light <on\|off>` | Unreleased | yes |
| `callssh project list [--file F]` | Unreleased | never; JSON, `~/` expanded |
| `callssh update [--dry-run] [-y] [--file F]` | Unreleased | yes, between a snapper pre/post pair; undone automatically on failure; needs root (not for `--dry-run`) |
| `callssh rollback N`, `callssh rollback --list` | Unreleased | yes, from the next boot; the current root is kept; needs root |
| `callssh apply [--dry-run]` | phase 2 | yes, snapshotted |

Commands that are not implemented are not shown. We do not ship stubs.
