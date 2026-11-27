# Changelog

All notable changes are documented here. Format: [Keep a Changelog](https://keepachangelog.com),
versioning: [SemVer](https://semver.org).

## [Unreleased]

### Added (shell, work in progress)
- Quickshell shell: Context Island, Project Rail with switcher (MOD+P), keyboard-first panels for quick settings, Wi-Fi, Bluetooth, sound, display and power.
- Hyprland config in Lua (0.57+): read-only system part in /usr/share/callssh, user entry file and user.lua.
- `callssh doctor` system-files check against MANIFEST.sha256.
- Theme render targets: hyprland (Lua), mako, hyprlock, quickshell.
- tests/hypr_lua_check.py validates the Lua config against Hyprland 0.57.2 stubs.

### Added
- Visual language "Chini" (docs/DESIGN.md) and themes chini (light) and lajvard (dark).
- callssh-theme crate: theme model and WCAG AA contrast checks enforced by tests.
- 16-color terminal palettes for both themes, contrast-tested.
- `callssh theme list | check | render <hyprland|foot|fuzzel>`.
- Installer ISO (alpha): archiso profile, `callssh-install` (guided, whole-disk,
  btrfs + snapper, systemd-boot) driving archinstall; config checked against
  archinstall by `tests/iso_config_check.py`. See docs/ISO.md, ADR 0007.
- Hyprland, foot and fuzzel defaults with the Chini theme; us/ir keyboard.
### Changed
- Default theme is now chini.
- Icons are real line icons, never tile patterns; projects take an optional `icon`.

## [0.0.1] - 2026-11-27
### Added
- `system.toml` schema v1: typed model, strict parser (unknown keys rejected),
  validator reporting all errors at once.
- `callssh config path | check | init` with atomic writes and backups.
- `callssh doctor`: read-only checks for OS, UEFI, btrfs root, required tools
  and config.
- Installer (alpha): preflight checks, resumable idempotent steps, dry-run.
- Docs: vision, architecture, ADRs 0001–0006, keybinding spec, config and CLI
  reference, roadmap, contributing and release process.
- CI: fmt, clippy (pedantic), tests, MSRV, shellcheck, Arch Linux container.
