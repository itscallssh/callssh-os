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
