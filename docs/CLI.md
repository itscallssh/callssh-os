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
| `callssh theme render <hyprland\|foot\|fuzzel> [--theme T] [--output F]` | Unreleased | writes F only; atomic, no backup (generated file) |
| `callssh update` | phase 1 | yes, snapshotted |
| `callssh rollback` | phase 1 | yes |
| `callssh apply [--dry-run]` | phase 2 | yes, snapshotted |

Commands that are not implemented are not shown. We do not ship stubs.
