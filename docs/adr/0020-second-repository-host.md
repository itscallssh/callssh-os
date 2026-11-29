# 0020. A second host for the simurvan channels: Codeberg

- Status: accepted (2026-11-30; Saman created codeberg.org/simurlabs/pkgs and the `CODEBERG_TOKEN` secret)
- Date: 2026-11-30
- Amends: [0004](0004-own-package-repo.md) (where the repository is published)

## Context
The simurvan repository is GitHub releases of `simurlabs/pkgs` and nothing
else. When GitHub is unreachable (an outage, or filtering from Iran, where
Saman and the first users are), `pacman -Sy` fails on `[simurvan]` and
`simurvan update` stops. `REPO_MIRRORS` in `packaging/repo.conf` has been
ready for a second host since ADR 0004 and empty.

Constraints: no paid hosting. Codeberg (non-profit Forgejo) offers releases
with the same download layout as GitHub (`/<owner>/<repo>/releases/download/<tag>/<file>`),
within a default storage quota of 1.5 GiB for releases, packages and LFS per
organisation (docs.codeberg.org FAQ, read 2026-11-30); more must be asked for.

## Decision
- codeberg.org/simurlabs/pkgs carries the **simurvan channels** (`testing`,
  `stable`, `testing-aarch64`, `stable-aarch64`): byte-for-byte copies of
  the GitHub releases, signatures included. Nothing is signed or rebuilt for
  the mirror, so it needs no signing key and cannot serve anything the
  repository key did not sign (`SigLevel = Required DatabaseRequired`).
- Not mirrored: the aarch64 base copy (`aarch64-core-*`, `aarch64-extra-*`,
  several GiB, over the quota) and `candidates` (CI's store, no client reads
  it). So `REPO_MIRRORS` (every release) stays empty, and a new
  `CHANNEL_MIRRORS` names hosts with the channels only; `pacman-repo.sh`
  writes them as further `Server` lines of `[simurvan]`, after GitHub.
- `packaging/mirror-sync.sh CHANNEL...` copies a channel: it verifies the
  GitHub database against the repository key, uploads the package files the
  mirror lacks (checked against the database's SHA-256 first), then the
  databases, then deletes files the database no longer names, then checks
  the mirror's database is the same bytes as GitHub's. Same order as
  publish-github.sh, so the mirror's database never names a missing file.
- It runs after every publish (Packages, Packages (aarch64), Promote) and
  daily in Promote's reconcile, so a missed run heals by itself. Its failure
  fails the job but never touches GitHub, which stays the source of truth.

## Consequences
- With GitHub down, `[simurvan]` syncs and updates from Codeberg. Arch's
  own packages already come from several hosts (ADR 0012); aarch64 base
  packages still depend on GitHub alone.
- The mirror can lag GitHub by one run; a stale mirror database is still a
  correctly signed, older channel, which pacman accepts (same as a slow
  Arch mirror). Promote's daily run bounds the lag to a day.
- Codeberg storage: the channels are a few tens of MiB; old package files
  are deleted with their channel entries.
- Token: `CODEBERG_TOKEN`, repository read/write on simurlabs/pkgs only.

## Rollback
Empty `CHANNEL_MIRRORS` in `packaging/repo.conf`: the next simurvan package
rewrites `[simurvan]` without the Codeberg line. The sync steps can stay or go.
