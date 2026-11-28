# 0011. Three repositories: source, packages, the user's config

- Status: proposed
- Date: 2026-11-28

## Context
Three kinds of artefact leave the project: the source with its installer ISO,
the signed pacman packages (ADR 0004), and the configuration of one machine
(`system.toml`, ADR 0003). A separate repository for the ISO, and one holding
the whole system configuration, were considered.

## Decision
- `simurlabs/os` holds the source and docs. The ISO is not committed (GitHub
  refuses files over 100 MB); it is a release asset of this repository,
  attached by the ISO workflow when a `v*` tag is pushed. A release file may
  be up to 2 GiB; the ISO is about 1.3 GB.
- `simurlabs/pkgs` holds the signed pacman repository, one release per channel.
  Packages are built from `simurlabs/os` and published there by CI.
- The configuration of a machine is the user's own `system.toml`, kept in a
  git repository of the user's choosing. The project ships defaults inside
  its packages; it does not host anyone's configuration.
- No separate ISO repository: it would need its own token and a second
  publish step, and add nothing a release does not already give.

## Consequences
- One place to download a release, with its checksum, next to its source.
- Rebuilding a machine is: install from the ISO, clone the config repository,
  `simurvan apply` (phase 2).
- The move to the `simurvan` organization renames both repositories:
  `packaging/repo.conf` (`REPO_URL`) and the `PKGS_TOKEN` secret change with it.
