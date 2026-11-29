# 0008. Undo updates in place; roll back by swapping the root subvolume

- Status: accepted
- Date: 2026-11-27

## Context
ADR 0006 promises that every system change can be reversed. Two kinds of
reversal are needed:

1. An update that fails or breaks the system, noticed while it runs.
2. A system the user wants back the way it was days ago, possibly one that
   no longer boots well.

`snapper rollback` changes the btrfs *default* subvolume. Our boot entries
and fstab name the root explicitly (`subvol=@`), which overrides the
default, so `snapper rollback` would silently do nothing at boot.

`/boot` is the FAT EFI partition. No snapshot contains it, yet the kernel
and initramfs there must match the modules in `/usr/lib/modules` of the
root that boots.

## Decision
- Layout (the Arch wiki's suggested snapper layout): `@` at `/`, snapshots
  in the separate subvolume `@snapshots` at `/.snapshots`, every btrfs
  mount by `subvol=` and never `subvolid=`.
- The kernel files of `/boot` are copied into `/var/lib/simurvan/boot`
  (inside `@`) by a pacman hook after every transaction and by
  `simurvan update` before its pre snapshot. Every snapshot therefore holds
  its own kernel.
- `simurvan update` wraps `pacman -Syu` in a snapper pre/post pair. If pacman
  fails or the health check fails, it runs `snapper undochange pre..post` on
  the live system and copies the kernel files of `pre` back into `/boot`.
  No reboot is needed.
- `simurvan rollback N` follows the wiki's "Restoring / to its previous
  snapshot" from the running system: the current `@` is renamed
  `@.broken-<UTC>`, `@snapshots/N/snapshot` is snapshotted read-write as the
  new `@`, and its kernel files go into `/boot`. It takes effect at the next
  boot. Every step that fails is undone.

## Consequences
- The ISO installer must create `@snapshots` and strip `subvolid=` from
  fstab and boot entries; `simurvan doctor` and both commands refuse to run
  on any other layout rather than give a false sense of safety.
- Snapshots taken before the kernel copy existed cannot be rolled back to;
  `simurvan rollback` refuses them with that reason.
- Old roots (`@.broken-…`) are kept until the user deletes them.
- `snapper undochange` restores files, not running processes: a service
  upgraded and restarted during a failed update keeps running its new code
  until it restarts. The health check runs before that matters in practice;
  a reboot settles it.

## Amendment (2026-11-27, found by tests/e2e)
`snapper undochange` alone did not undo an upgrade: snapper 0.13.2 did not
list a file whose content changed while its mtime stayed the same, and
pacman sets mtimes from the package. After `undochange`, `simurvan update`
now copies every file of every package that changed back from the pre
snapshot (`cp -a --reflink`, replacing rather than writing into files in
use) and removes files only the new versions had (crate simurvan-system,
`pkgfiles`). The end-to-end test covers it.
