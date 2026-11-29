# 0003. One validated TOML file describes the machine

- Status: accepted
- Date: 2026-11-27

## Context
Dotfile setups spread state across dozens of files in different formats,
which makes machines impossible to reproduce and changes hard to review.

## Decision
`~/.config/simurvan/system.toml` is the source of truth. It has a required
`schema_version`, rejects unknown keys, and is validated with all errors
reported at once. Downstream configs (Hyprland, apps) are generated from it.

## Consequences
- Typos fail loudly instead of falling back to defaults.
- Schema changes need a version bump and a migration.
- Users who hand-edit generated files are warned, never silently overwritten.
