# 0012. Arch from a dated snapshot, per channel

- Status: accepted; one date for all channels since [0013](0013-stable-channel-by-promotion.md)
- Date: 2026-11-29
- Refines: [0004](0004-own-package-repo.md) (how the desktop stack is pinned)

## Context
ADR 0004 promised that Hyprland, Quickshell and Qt reach users only after
our tests. Pinning those packages one by one in our repository, on top of
a rolling Arch, does not hold:

- Arch packages depend on exact library versions (`hyprland` 0.57.2 needs
  `libhyprutils.so=13`, `libaquamarine.so=15`, `libre2.so=11`...). When Arch
  bumps one of them, `pacman -Su` refuses the whole upgrade, because the
  pinned package still needs the old one: every update on every machine
  stops until someone re-pins.
- Quickshell is built against one exact Qt, so the whole `qt6-*` set would
  have to be pinned with it, and so would anything else from Arch that
  links Qt.

The pinned set never ends; the failure mode is "no updates at all".

## Decision
Pin **all** of Arch, by date. Arch's repositories ([core], [extra],
[multilib]) are read from the Arch Linux Archive as they were on one day:
`https://archive.archlinux.org/repos/YYYY/MM/DD/$repo/os/$arch`, the
documented way to hold a system at a date. Everything on a machine then
comes from one consistent moment, and that moment is the one the tests ran.

- The day per channel is in `packaging/snapshot.conf`.
- The `simurvan-snapshot` package (version = the date, in our signed
  repository) owns `/etc/pacman.d/simurvan-archive`, the server list for
  that day. `simurvan` depends on it.
- `packaging/pacman-repo.sh` points the Include lines of [core], [extra]
  and [multilib] at that file, and back at the mirrorlist if the file is
  missing, so pacman always has servers. Live mirrors and the archive are
  never mixed in one repository (the archive's documented warning).
- Downloads: the archive alone is too slow for a whole install (single
  files stalled below 1 byte/s in the ISO end-to-end test). The list also
  names live Arch mirrors as pacman `CacheServer`s: pacman asks them for a
  package file by its exact name and version before the archive, never for
  a database, and checks each file against the signature in the snapshot's
  database. A version a mirror no longer carries comes from the archive.
  The snapshot still decides every version; only where the bytes come from
  changes.
- The installer sets the live system's mirrorlist to the same day before
  archinstall runs: a new machine is exactly the tested snapshot.
- `simurvan update` syncs, installs a newer `simurvan-snapshot` alone if the
  channel moved, syncs again, and only then snapshots and upgrades, so the
  move to a new day is one update.
- A date only moves forward, in a pull request whose CI and ISO end-to-end
  test pass on it. testing moves about weekly; stable moves to a testing
  date that has been out for at least 7 days.

## Consequences
- No update is ever blocked by an Arch library bump, and Hyprland, Qt and
  Quickshell always match the rest of the system.
- Security fixes reach a channel when its date moves: about a week for
  testing, about two for stable. A fix that cannot wait moves the date
  early (same pull request, same tests).
- The Arch Linux Archive is one host and not meant as a mass mirror; one
  stalled file fails a whole install (seen in the ISO end-to-end test,
  2026-11-29). Package caches on live mirrors carry most of the bytes;
  `ARCHIVE_MIRRORS` adds Arch's official archive mirror
  (umea.archive.pkgbuild.com) for databases and older files. Before many users, we run our own copy of the days we ship.
- `simurvan doctor` (`arch-snapshot`) fails if pacman.conf names the list
  and the list is gone, warns on live mirrors or a snapshot older than 45
  days.
