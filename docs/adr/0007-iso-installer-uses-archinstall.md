# 0007. The ISO installer drives archinstall

- Status: accepted; to be superseded by [0022](0022-native-installer.md) (own installer) when ROADMAP phase 1B is done
- Date: 2026-11-27

## Context

To test Simurvan end to end we need a bootable ISO that installs a full
system to an empty disk. Partitioning, formatting and installing a
bootloader are the most dangerous things an installer does, and the hardest
to get right across hardware.

## Decision

The ISO is the archiso `releng` profile plus a small overlay. `simurvan-install`
asks a few questions, writes an archinstall config (`user_configuration.json`
format) and runs archinstall `--silent`. Simurvan only adds what archinstall
does not do: snapper configs, the `simurvan` binary, fonts, theme files and the
first-boot snapshot.

The generated config is tested against the archinstall version on the ISO
(`tests/iso_config_check.py`), so an upstream format change fails the test
instead of a user's install.

## Consequences

- We reuse the official, widely used installer for the risky parts.
- We depend on archinstall's config format, which changes between releases;
  the test above is the guard, and the ISO pins the version it ships.
- archinstall 4.5 skips snapper setup for layouts read from a config file,
  so simurvan-install configures snapper itself.
- Layout is fixed for now: 1 GiB EFI + one btrfs partition (`@ @home @log
  @pkg`, zstd), zram swap, systemd-boot. No dual boot, no encryption yet.
