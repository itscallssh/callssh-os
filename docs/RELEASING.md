# Releasing

- Versioning: [SemVer](https://semver.org). Pre-1.0, minor bumps may break.
- Channels: `nightly` (every merge) → `testing` (tagged pre-release) →
  `stable` (after ≥ 7 days in testing with no open critical bugs).

## Checklist
1. CI green on `main`.
2. Move *Unreleased* in `CHANGELOG.md` to the new version with the date.
3. Bump `version` in the root `Cargo.toml` and `VERSION` in `installer/install.sh`.
4. Tag `vX.Y.Z`, signed: `git tag -s vX.Y.Z -m "vX.Y.Z"`.
5. Publish packages to `testing`; promote to `stable` after the soak period.

## Moving a channel's Arch snapshot (ADR 0012)

1. Pick the day: the newest complete one in https://archive.archlinux.org/repos/
   (yesterday, UTC). For stable: a testing date that has been out 7 days.
2. Change `SNAPSHOT_testing` (or `SNAPSHOT_stable`) in `packaging/snapshot.conf`
   in a pull request. CI and the ISO end-to-end test install and update from
   that day; only a green run is merged.
3. After the merge the Packages workflow publishes `simurvan-snapshot` with
   the new date; machines move with their next `simurvan update`.

A security fix that cannot wait for the weekly move: the same steps, now.
