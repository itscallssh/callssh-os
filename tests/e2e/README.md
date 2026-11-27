# End-to-end tests in a real VM

Both scripts boot a disposable Arch Linux ARM VM in QEMU (no KVM needed) on
a real btrfs disk with the callssh layout (`@`, `@snapshots`, `@home`,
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

```sh
# Debian arm64 host, as root:
apt install qemu-system-arm btrfs-progs dosfstools mtools linux-image-arm64
mkdir rootfs && tar -xpzf ArchLinuxARM-aarch64-latest.tar.gz -C rootfs
cargo build --release -p callssh-cli
tests/e2e/run-aarch64.sh "$PWD/rootfs" target/release/callssh /tmp/e2e
tests/e2e/screenshot-aarch64.sh "$PWD/rootfs" target/release/callssh /tmp/shot
```

Never run the guest scripts on a real machine.
