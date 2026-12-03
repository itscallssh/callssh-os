# End-to-end tests in a real VM

Both scripts boot a disposable Arch Linux ARM VM in QEMU (no KVM needed) on
a real btrfs disk with the Simurvan layout (`@`, `@snapshots`, `@home`,
`@log`, `@pkg`, mounted by name) and a separate FAT `/boot`.

## `run-aarch64.sh`: update, undo and rollback

Runs `guest.sh` with real pacman, snapper and btrfs, over three boots:

| | What is proven |
|---|---|
| setup | snapper config with `@snapshots` exactly as the installer does it; doctor's `rollback` check passes |
| A | `update --dry-run` as a normal user lists the upgrade and changes nothing |
| B | a good update is kept; the `/boot` copy follows the new initramfs |
| C | an update that breaks `qs` is detected and undone in place |
| D | an update that deletes the initramfs is detected, undone, kernel files put back |
| E-G | refused while another update runs, while pacman holds its lock, and without root |
| H | `rollback` to the snapshot before B; its initramfs goes back into `/boot` |
| stage 2 | after the reboot: packages, files and `/boot` are as before B, the old root is kept as `@.broken-…`, snapshots survived, updates work again |
| J | an update hangs inside pacman after deleting the initramfs; the journal says `pacman`; the power is cut (sysrq b: no sync, no unmount) |
| stage 3, K | the boot service undid it: journal finished, packages, files and `/boot` as before the cut, pacman's stale lock gone, doctor clean, `--recover` again is a no-op, updates work, snapper never sees the journal |

## `screenshot-aarch64.sh`: the real desktop

Installs Hyprland 0.57.2 and Quickshell 0.3.2 (virtio-gpu, Mesa llvmpipe),
sets the user up with `setup-user` as the installer does, logs in on tty1 so
`.bash_profile` starts Hyprland, and takes grim screenshots (`shots.sh`):
the island, a terminal, quick settings, power, the project switcher and the
Lajvard theme. Use `SHOT_STEP=build|start|collect` on runners that cannot
wait for the whole run in one command.

The root filesystem is the pinned aarch64 copy (ADR 0016), built the way
the E2E workflow builds it; the guest installs the desktop from the
published `[simurvan]`, `[simurvan-core]` and `[simurvan-extra]` (ADR 0018),
so it needs network.

```sh
# Debian arm64 host, as root (Arch's pacman and makepkg from Debian's
# pacman-package-manager and makepkg packages):
apt install qemu-system-arm btrfs-progs dosfstools mtools linux-image-arm64 \
  libarchive-tools pacman-package-manager makepkg arch-install-scripts gnupg
export GNUPGHOME=$(mktemp -d)   # a throwaway key: pacstrap wants the copy signed
gpg --batch --quick-gen-key --passphrase '' 'throwaway <shot@simurvan.invalid>' ed25519 sign never
export KEY_FPR=$(gpg --with-colons --list-keys shot@simurvan.invalid | awk -F: '/^fpr/ { print $10; exit }')
bash packaging/aarch64-snapshot.sh all /tmp/a64
bash packaging/build-aarch64.sh /tmp/a64 /tmp/pkgs
bash packaging/make-repo.sh /tmp/a64/repo/simurvan /tmp/pkgs/*.pkg.tar.zst
SIMURVAN_REPO=/tmp/a64/repo/simurvan bash packaging/aarch64-rootfs.sh /tmp/a64 "$PWD/rootfs" \
  base snapper btrfs-progs pacman-contrib fakeroot simurvan simurvan-keyring
cargo build --release -p simurvan-cli
tests/e2e/run-aarch64.sh "$PWD/rootfs" target/release/simurvan /tmp/e2e
tests/e2e/screenshot-aarch64.sh "$PWD/rootfs" target/release/simurvan /tmp/shot
```

Never run the guest scripts on a real machine.

## `iso-x86_64.sh`: the real install (x86_64, UEFI)

Builds nothing itself: give it an ISO from `iso/build.sh`. The ISO boots in
QEMU with OVMF and installs itself unattended (`simurvan-install --answers`,
started through archiso's `script=` parameter); the installed system then
boots from its own disk with systemd-boot, four times (`iso-guest.sh`):

| boot | What is proven |
|---|---|
| 1 | installed in under 15 minutes; `@`/`@snapshots`; systemd-boot; doctor has no failures; recovery service and snapper filter; Hyprland and qs start; `installer/install.sh --dry-run` as the user passes every preflight check, lists every step and changes nothing; `simurvan-keyring` installed, its key trusted by pacman, `[simurvan]` first in pacman.conf with signatures required; a real update from the Arch mirrors that syncs the published signed `[simurvan]` database and keeps the simurvan under test; a good canary update kept; one that deletes the initramfs undone; rollback |
| 2 | the rolled-back system; then a power cut (sysrq b) while pacman is half way through an update that deleted the initramfs, with the fallback entry armed |
| 3 | the machine came up from the fallback entry (`simurvan-fallback-<hash>.conf`); the update was undone, the normal entry is the default again |
| 4 | the normal entry boots, with the restored initramfs |

```sh
# Ubuntu/Debian x86_64 host with KVM:
apt install qemu-system-x86 qemu-utils ovmf libarchive-tools python3
python3 tests/e2e/make_packages.py --no-qs /tmp/pool
tests/e2e/iso-x86_64.sh out/simurvan-*.iso /tmp/pool /tmp/iso-e2e
```

## `gpu-x86_64.sh`: how the login screen and the desktop draw (ADR 0036)

Installs unattended from the ISO (`gpu-live.sh`), then boots the installed
disk and runs `gpu-guest.sh`. CI runs both cases as the job `gpu`, next to
the other jobs.

| case | What is proven |
|---|---|
| `vmware` | on `-device vmware-svga`: vmwgfx is bound; `machine.txt` names the quirk; `client.env` holds the software set, `env.lua` does not; the greeter's layer is on the screen and its screenshot passes `check_greeter.py`; the greeter's `qs`, the shell, and Nautilus (opened with Super+E, then through D-Bus activation) draw in software; neither Hyprland does; systemd's user manager has the set; doctor reports it |
| `watchdog` | boot 1: the greeter shows nothing (test-only file): text login on tty1 and the journal line naming the GPU within 30 s of greetd; the retry is remembered; doctor. Boot 2: the greeter is retried in software, draws (pixels judged), is kept for the GPU; after the login the shell shows nothing: shell-watch says so, restarts it in software with a notification, then says software drew nothing either; doctor |

QEMU's VMware SVGA has no 3D, so it does not reproduce VMware Workstation's
dmabuf path; it proves detection, where the environment goes and a drawn
screen.

```sh
tests/e2e/gpu-x86_64.sh out/simurvan-*.iso /tmp/gpu-e2e vmware
tests/e2e/gpu-x86_64.sh out/simurvan-*.iso /tmp/gpu-e2e watchdog
```

