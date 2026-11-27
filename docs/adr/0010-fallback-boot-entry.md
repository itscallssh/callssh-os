# 0010. Boot the kernel from before the update while an update runs

- Status: accepted
- Date: 2026-11-28

## Context
ADR 0009's recovery is a service: it only helps a machine that boots. A
power cut while pacman replaces the kernel or the initramfs can leave
`/boot` (FAT, outside every snapshot) without a working pair, and then the
normal systemd-boot entry starts nothing.

## Decision
After the pre snapshot and before pacman, `callssh update` copies the files
the normal entry boots (kernel, microcode, initramfs) to
`/boot/callssh-fallback/`, writes the entry `callssh-fallback.conf` with the
normal entry's options, and makes it the default with `bootctl set-default`
(the `LoaderEntryDefault` EFI variable). When the update ends, verified or
undone, `bootctl set-default ""` makes the normal entry the default again.
If the undo fails, the fallback stays the default.

Cut off half way, the next boot starts the pre-update kernel; its modules
are exactly the ones the undo puts back, so the recovery service runs on a
consistent system, undoes the update and takes the fallback off. If the
update had been verified but the fallback was not taken off yet, recovery
takes it off and reboots into the new kernel (`--reboot-if-needed`).

If the fallback cannot be set up, the update does not start. Machines with
no systemd-boot entry (a VM booted with `-kernel`) have nothing to fall
back to and skip it. Copies are skipped when identical.

## Consequences
- An update can no longer leave the machine unable to boot through
  `/boot`: proven by tests/e2e/iso-x86_64.sh, which deletes the initramfs
  in the middle of pacman, cuts the power, and checks that the next boot
  came up from `callssh-fallback.conf` and recovered.
- About one more kernel and initramfs on the EFI partition (1 GiB).
- The fallback entry stays in the menu between updates: the kernel from
  the start of the last update, bootable by hand.
