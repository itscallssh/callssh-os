# 0033. The keyboard's own modules in the initramfs

- Status: accepted
- Date: 2026-12-02

## Context

An encrypted root (the default, ADR 0027 E) is unlocked by a passphrase
typed in the initramfs. mkinitcpio's `keyboard` hook adds the usual
keyboard drivers (USB HID, PS/2, some I2C), and `autodetect` trims what
hooks add. A keyboard behind another bus is not in that set: virtio,
Surface's aggregator, Apple SPI and T2, some I2C keyboards behind Intel
LPSS. On those machines the live ISO types fine (it loads every module)
and the installed system cannot be unlocked. Lists of modules per laptop
model go stale and never cover the next model.

## Decision

1. The installer reads the modules from the machine itself
   (`simurvan_system::input`): every input device with all letter keys
   (`capabilities/key`) is a keyboard; its modules are the drivers' modules
   of that device and of every device above it in `/sys/devices`.
   Bluetooth keyboards and virtual ones (made by a program) are left out:
   neither can work before the disk is unlocked.
2. They go into `/etc/mkinitcpio.conf.d/simurvan-input.conf`, which adds
   each to `MODULES` when the kernel being built has it (`modinfo -k
   $KERNELVERSION`), so a later kernel that renamed or dropped a module
   does not fail mkinitcpio. `MODULES` is not trimmed by `autodetect`. Not
   `MODULES+=(name? …)`: mkinitcpio's `systemd` hook copies `MODULES` as
   it is into the image's `modules-load.d`, and systemd-modules-load
   fails on `name?` at every boot (found by the install E2E's service
   errors, run 46946869325).
3. After `mkinitcpio -P`, an encrypted install reads every default image
   (`lsinitcpio -l`) and stops, naming the modules, when one lacks a module
   that is not built into the kernel: better a stopped install than a disk
   no one can open.
4. Before anything is written, the hardware report (ADR 0025) has a
   `keyboard` line, and, when a module is not shipped with the kernel
   (`modules.dep`, `modules.builtin`), an `encryption` note. Then *How*
   preselects No and says why, and an unattended install with
   `ENCRYPT=yes` is refused before the disk is touched.

## Not in this decision

- Re-reading the keyboards after the install (a new keyboard, a module
  renamed by a kernel update) and rebuilding the initramfs: that needs a
  rebuild path inside `simurvan update` that keeps Limine's slots in step;
  its own decision.

## Test

- Unit: sysfs shapes for USB (xhci, usbcore, usbhid, hid-generic), PS/2
  (atkbd, built-in i8042), I2C HID behind LPSS, virtio; a power button is
  not a keyboard; Bluetooth and uhid are left out; the drop-in; modules
  found in a kernel and in an image (built-in ones never missing); the
  install writes the drop-in before mkinitcpio and checks the image after;
  an image without them stops it; the report's lines; *How* preselects No.
- Dual-boot ISO E2E: the disk's boots have no PS/2 (`i8042=off`), only a
  virtio keyboard. The passphrase is typed at the boot screen and the
  password at the login screen; the guest checks the drop-in, the image,
  and that no PS/2 keyboard exists.
