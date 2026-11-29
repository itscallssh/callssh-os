# 0015. Quickshell built for the snapshot's Qt

- Status: accepted
- Date: 2026-11-29
- Refines: [0004](0004-own-package-repo.md), [0012](0012-dated-arch-snapshots.md)

## Context
Quickshell uses Qt's private QtQuick API, which Qt may change between patch
releases; it checks at start and warns. On the 2026/11/28 snapshot Arch has
Qt 6.12.1 and still Quickshell 0.3.2-1, built against Qt 6.12.0:

> Quickshell was built against Qt 6.12.0 but the system has updated to
> Qt 6.12.1 without rebuilding the package. This is likely to cause
> crashes, so the quickshell package must be rebuilt.

The ISO end-to-end test showed what that can look like: in one of three
runs the shell never appeared after the login, and the login screen's
icons were missing in two. Arch has not rebuilt it (the archive's newest is
0.3.2-1 of 2026-10-08), and the snapshot cannot go back to Qt 6.12.0
without breaking the forward-only rule.

## Decision
Simurvan builds Quickshell itself, from Arch's PKGBUILD
(`packaging/quickshell`), against the snapshot's Qt, and serves it from
the `[simurvan]` repository, which pacman reads before Arch's.

- The build runs on a machine that follows the snapshot
  (`packaging/use-snapshot.sh`: the snapshot's servers, `pacman -Syyuu`):
  the Packages workflow, and the ISO build when the version is not
  published yet; otherwise the ISO takes the published, signed file.
- The package depends on the exact Qt it was built with
  (`qt6-base=6.12.1`, likewise qt6-declarative and qt6-wayland, any
  pkgrel), so pacman never installs one without the other.
- The version is Arch's with a Simurvan pkgrel (`0.3.2-1.1`). A snapshot
  move that changes Qt needs a new pkgrel: Packages refuses to republish a
  version whose contents differ.
- The ISO's login screen draws its few icons on a canvas (`Glyph`), not a
  Shape, so they are there in the first frame on any renderer.

## Consequences
- The shell and the login screen run on a Quickshell that matches its Qt.
- Simurvan follows Quickshell releases by hand: a new upstream version is a
  new PKGBUILD version here, tested like any change.
- The Packages run that builds it takes minutes longer, once per version.
- The ISO end-to-end test checks that the installed Quickshell is this
  build and that the shell's log has no Qt mismatch warning.
