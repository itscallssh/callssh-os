# Updates and rollback

callssh OS never asks you to trust an update. Every update can be taken
back, automatically when it goes wrong and by one command when you change
your mind. Design: [ADR 0008](adr/0008-rollback-by-subvolume-swap.md).

## `sudo callssh update`

1. Checks: root, no other update or pacman running, the btrfs layout below.
2. Copies the kernel files of `/boot` into the root (so the snapshot has them).
3. Snapshot *before* (snapper pre).
4. `pacman -Syu` (add `-y` to skip pacman's questions).
5. Snapshot *after* (snapper post).
6. Health check: `pacman -Dk`; every installed kernel has its `vmlinuz` and
   initramfs in `/boot`; `pacman`, `snapper`, `Hyprland`, `qs` and `callssh`
   start.
7. Healthy: old snapshots are pruned to `update.keep_snapshots`.
   Not healthy, or pacman failed: everything is undone in place
   (`snapper undochange`, then every file of the changed packages copied
   back from the before snapshot) and the old kernel goes back into `/boot`.

`callssh update --dry-run` lists what would be upgraded and changes nothing.

## `sudo callssh rollback N`

`callssh rollback --list` shows the snapshots; a "before" snapshot is the
system just before an update. `sudo callssh rollback N` makes snapshot N
your whole system (everything except `/home`, `/var/log` and the package
cache) from the next boot. The current system is kept as the subvolume
`@.broken-<time>`.

## The layout it needs

```text
@            /             the system
@snapshots   /.snapshots   snapper's snapshots of @
@home        /home
@log         /var/log
@pkg         /var/cache/pacman/pkg
```

All mounted by `subvol=`, never `subvolid=`. The callssh ISO sets this up;
`callssh doctor` checks it (`rollback`).

## If the machine does not boot

From the callssh ISO (or any Arch ISO):

```sh
mount -o subvolid=5 /dev/<root-partition> /mnt
ls /mnt/@snapshots                     # pick a number N
mv /mnt/@ /mnt/@.broken
btrfs subvolume snapshot /mnt/@snapshots/N/snapshot /mnt/@
mount /dev/<efi-partition> /mnt/@/boot  # put its kernel back
cp /mnt/@/var/lib/callssh/boot/* /mnt/@/boot/
umount -R /mnt && reboot
```

## Cleaning up

Old roots stay until you delete them:

```sh
sudo mount -o subvolid=5 /dev/<root-partition> /mnt
sudo btrfs subvolume delete /mnt/@.broken-<time>
sudo umount /mnt
```
