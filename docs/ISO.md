# Building and testing the ISO

The ISO boots a live system with `simurvan-install`, which installs Simurvan
OS to a disk you choose. Alpha: use it in a virtual machine.

## Build (on any Arch Linux machine, or in GitHub Actions)

```sh
sudo pacman -S --needed archiso rust
git clone https://github.com/simurlabs/os && cd os
sudo iso/build.sh            # about 15-30 min, needs ~6 GB free in /var/tmp
ls out/                      # simurvan-YYYY.MM.DD-x86_64.iso and .sha256
```

`build.sh` copies archiso's `releng` profile, adds the overlay in
`iso/profile`, builds the `simurvan` package (`packaging/build-packages.sh`;
what it installs and where: `packaging/stage.sh`, from `system/`) and adds
Vazirmatn and Libron (iso/fetch-fonts.sh, checksum-pinned), then runs `mkarchiso`. The installer puts
`simurvan` and `simurvan-keyring` into the new system with `pacman -U`, so
pacman owns every file, and adds the signed `[simurvan]` repository to its
`pacman.conf` (`packaging/pacman-repo.sh`): later updates come from there.

## Test in a VM (QEMU / virt-manager)

Hyprland needs 3D acceleration, so use virtio-gpu with OpenGL.

```sh
sudo pacman -S --needed qemu-full edk2-ovmf
qemu-img create -f qcow2 simurvan.qcow2 40G
cp /usr/share/edk2/x64/OVMF_VARS.4m.fd simurvan-vars.fd
qemu-system-x86_64 -enable-kvm -m 6G -smp 4 -cpu host \
  -drive if=pflash,format=raw,readonly=on,file=/usr/share/edk2/x64/OVMF_CODE.4m.fd \
  -drive if=pflash,format=raw,file=simurvan-vars.fd \
  -drive file=simurvan.qcow2,if=virtio \
  -cdrom out/simurvan-*.iso -boot d \
  -device virtio-vga-gl -display gtk,gl=on \
  -nic user,model=virtio-net-pci
```

In virt-manager: firmware **UEFI**, video **Virtio** with **3D acceleration**,
display **Spice** with **OpenGL**, disk 40 GB, RAM 6 GB.

1. Boot the ISO, then run `simurvan-install` (try `--dry-run` first).
2. Pick the virtual disk, set user and password, type the disk path to confirm.
3. When it says Done: power off, remove the ISO (drop `-cdrom ... -boot d`),
   boot again: Simurvan opens at its login screen; log in with the password
   you chose, and the desktop starts with the Chini theme. (Boot menu:
   hold Space while the machine starts.)

Unattended: `simurvan-install --answers FILE`, where FILE has `DISK=`,
`USERNAME=`, `PASSWORD=`, `HOSTNAME=`, `TIMEZONE=` and `ERASE=` repeating
`DISK` (the typed confirmation). Values are read literally, never run. The
x86_64 end-to-end test installs this way (tests/e2e/iso-x86_64.sh).

## What to check after install

| Check | Expected |
|---|---|
| `simurvan doctor` | os, uefi, root-fs, rollback, update, pacman, snapper, hyprland, quickshell: pass |
| `snapper list` | snapshot "simurvan: fresh install" |
| `MOD+Return` / `MOD+Space` / `MOD+/` | terminal / launcher / key sheet |
| `Alt+Shift` | switch keyboard us / ir |
| `simurvan theme check` | chini: ok, lajvard: ok |

Report anything else as an issue with `simurvan doctor` output and
`/var/log/archinstall/install.log`.

## Known limits (alpha)

- Whole-disk install only; no dual boot, no disk encryption yet.
- The desktop is Hyprland with the Chini theme; the Chini shell (rail,
  island, palette) arrives in phase 3.
- VirtualBox without 3D acceleration may not start Hyprland.

## Planned: Simurvan's own installer (ADR 0022)

ROADMAP phase 1B replaces `simurvan-install` and archinstall with a Rust installer (terminal interface on tty1, `--answers` for unattended installs) that installs Limine (ADR 0021). Until then this page describes the ISO as it is.
