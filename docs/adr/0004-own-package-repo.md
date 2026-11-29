# 0004. Our own pacman repo with release channels

- Status: accepted; the pinning is done by date, see [0012](0012-dated-arch-snapshots.md); stable by promotion, see [0013](0013-stable-channel-by-promotion.md)
- Date: 2026-11-27

## Context
Most breakage on rolling desktops comes from an upstream release of the
compositor, shell toolkit or Qt landing untested.

## Decision
Host a signed pacman repository with `nightly`, `testing` and `stable`
channels. Desktop-critical packages (Hyprland, Quickshell, Qt and our own)
are pinned there and promoted only after CI and at least one week in testing.
Everything else comes from Arch.

## Consequences
- We carry the cost of building and promoting packages.
- A local mirror of the repo also solves installs on restricted networks.
