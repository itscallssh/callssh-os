# Vision

## One sentence

callssh OS is a keyboard-first Linux desktop for developers that remembers your
work and never breaks.

## Who it is for

Developers who live in a terminal and an editor, want a beautiful system with
strong defaults, and are tired of fixing their desktop after updates.

**Not for (yet):** people who want a mouse-first desktop, a GNOME/KDE
replacement for non-technical users, or support for every distribution.

## Principles, in priority order

When two principles conflict, the higher one wins.

1. **Stability.** A feature that can break the base system does not ship.
   Every change to the system is snapshotted and reversible.
2. **Keyboard first.** Every action has a key and is reachable from the
   palette. The mouse works, but is never required.
3. **Logic in the core, thin UI.** Behaviour lives in tested Rust code; the
   QML shell only displays state and sends intents.
4. **Reproducible.** The machine is described by one file. If it is not in
   `system.toml`, it is not part of the system.
5. **Fast.** Explicit, measured budgets for memory, startup and latency.
6. **Beautiful by default.** Screenshots should look good without tweaking.
7. **Its own system.** callssh OS borrows no other desktop's look, configs
   or tools. Arch Linux is only the package base (ADR 0001); everything the
   user sees and touches is designed and built here.

## How it differs from dotfile-based setups

| | Dotfile setups | callssh OS |
|---|---|---|
| Configuration | many files, edited by hand | one validated `system.toml` |
| Updates | straight from upstream | tested repo + snapshot + auto-rollback |
| Work context | lost on reboot | project workspaces restore it |
| Discovery | read the docs | palette + shortcut hints teach you |

## Success looks like

- Phase 1: the author daily-drives it for 30 days with zero breakages.
- 0.5: 1,000 GitHub stars and outside contributors.
- 1.0: two consecutive releases with no critical bugs; an active plugin
  community and recurring sponsors.
