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

The ISO is compressed for size (the release profile). For a quick build you
will not publish, `sudo SIMURVAN_ISO_COMPRESSION=fast iso/build.sh` stores
the same files in zstd: larger, and about ten minutes faster (ADR 0037).
Pull request checks build that way; the ISO says which in
`simurvan/build-profile`, and only a release build is ever signed.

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

1. Boot the ISO: it starts with no menu, shows SIMURVAN and opens the
   installer (ADR 0026). For the ISO's menu (to add a kernel option such
   as `nomodeset` with `e`, or the screen-reader entry), press a key
   (Space) in the first second after the firmware's logo, when Limine
   starts; on BIOS, hold Shift. Leaving the installer gives a
   shell; `simurvan-install` starts it again (try `--dry-run` first).
2. *This computer* lists what the machine needs (ADR 0025): only a *stop*
   line (legacy BIOS, Secure Boot on, a failing disk) holds the install
   back, and it says how to clear it. Pick the virtual disk, set user and password, type the disk path to confirm.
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
| `simurvan doctor` | os, uefi, root-fs, rollback, update, boot (Limine), pacman, snapper, hyprland, quickshell: pass |
| `snapper list` | snapshot "simurvan: fresh install" |
| `MOD+Return` / `MOD+Space` / `MOD+/` | terminal / launcher / key sheet |
| `Alt+Shift` | switch keyboard us / ir |
| `simurvan theme check` | chini: ok, lajvard: ok |

Report anything else as an issue with the `simurvan doctor` output and what
the installer printed (its last screen names the step that stopped).

## Known limits (alpha)

- Whole disk or free space next to another system (ADR 0023), with optional
  LUKS2 encryption of the root (ADR 0024). Secure Boot must be off (a *stop*
  line on *This computer*); the ESP itself is never encrypted.
- Installing needs no network: the base system is unpacked from the image
  on the ISO (ADR 0027). An ISO built with `SIMURVAN_ISO_IMAGE=0` downloads
  from the snapshot's servers instead (ADR 0012, 0019).
- The desktop is Hyprland with the Chini theme; the Chini shell (rail,
  island, palette) arrives in phase 3.
- VirtualBox without 3D acceleration may not start Hyprland.

## Virtual machines

- **QEMU, virt-manager, GNOME Boxes:** virtio-gpu, best with 3D (above).
  Not QEMU's `-vga vmware` (`vmware-svga`): Linux's vmwgfx refuses it (it
  has no pitchlock, QEMU bug 1037606) and the screen stays black.
- **VMware Workstation, Fusion, ESXi (`vmwgfx`):** Hyprland cannot show
  what apps draw with VMware's GPU (Hyprland #16175, aquamarine #360), so
  on vmwgfx Simurvan has every app it starts draw in software (ADR 0036):
  `/etc/simurvan/client.env` lists the variables, and
  `/etc/simurvan/machine.txt` says `quirk vmwgfx`. It works, but the
  desktop is slower than with GPU drawing; give the VM 2 or more CPUs. An
  app you start from your own key needs `simurvan.client` in front of it
  (see `keys.lua`) to draw the same way.
  Simurvan's own build of Hyprland (ADR 0038) carries a fix for the cause:
  it releases the TTM surface handles vmwgfx hands out, which Arch's
  Hyprland cannot. It is built and tested on every other GPU, but nobody
  has run it on VMware yet (QEMU cannot run vmwgfx), so software drawing
  stays the default there. To try GPU drawing, delete the first line of
  `/etc/simurvan/client.env` and the variables below it, and log in again;
  if the screen stays black, the watchdog above brings back the text
  login and software rendering. Reports of how it went are welcome.
- **Any VM or GPU:** if the login screen stays black, Simurvan gives you the
  text login on the same screen after 20 s, and the next start tries
  software rendering. `simurvan doctor` (check `graphics`) and
  `journalctl -t simurvan-greeter -t simurvan-shell-watch` say what
  happened.

## Simurvan's own installer (ADR 0022)

The ISO starts `simurvan-install` on tty1: it checks the network against the
snapshot's servers (netcheck), then runs `simurvan-installer`, a terminal
interface in Rust: *Welcome* (checks), *Keyboard*, *Machine* (the hardware
report), *Where* (the disk; the USB stick and busy disks are never offered),
*How*, *You* (user, computer name), *Time zone*, *Look again* (everything
that will be erased and written; type the disk's path to begin),
*Installing*.

The keyboard comes first and is loaded on the console the moment it is
chosen (`loadkeys`), so the disk's passphrase and the password are typed
exactly as they will be at the boot screen and the login screen. Only
keyboards that systemd's `kbd-model-map` gives a graphical layout are
offered: the install writes `KEYMAP=` in `/etc/vconsole.conf` (console and
boot screen) and `/etc/simurvan/keyboard.lua` (that layout, Persian second,
read by the login screen's and the desktop's Hyprland). An answers file
with a keyboard that has no graphical layout is refused before any disk is
touched. ISO E2E installs with German (the password is typed as on a
German keyboard at the login screen); the dual-boot run types the disk's
passphrase as on a German keyboard at the boot screen.

When the install has finished, the installer writes everything out and
lets go of the disk (sync, unmount, the encrypted root closed) before
*Done* asks for the USB stick to be removed; the live system runs from the
stick. It says how that went in `/run/simurvan/released` (`ok`, or the
error, and then *Done* says to leave the stick in). It partitions (whole disk or free space:
a 1 GiB ESP of its own + btrfs with `@ @home @snapshots @log @pkg`, LUKS2
if chosen), installs Arch as of the snapshot day and
Simurvan, and installs Limine (ADR 0021) with both fallback slots, then
verifies the result before offering the reboot.

The name is drawn large above every screen that has the room; there is no
small name in a corner. The steps sit as a rail at the card's left on
screens of 118 columns and 24 rows or more (each step on its own row, done
ones checked, the current one lit, "step N of 9" under them), and as one
line above the card on smaller ones (marks only where it is narrow).

The console (live and installed) uses Simurvan's own font, sized for the
screen by `simurvan-console-font.service` (`/usr/share/simurvan/bin/console-font`:
the largest of 16/20/24/28/32 px that leaves 45 rows and 120 columns,
written as `FONT=` in `/etc/vconsole.conf` unless the owner set another
font). It is Terminus Bold with the glyphs the installer draws that
Terminus lacks (check, cross, spinner, dots); `packaging/console-font/make.py`
makes it from the pinned Terminus package and `tests/console_font_test.sh`
checks the shipped files are its output and hold every character the
installer uses. *Installing*
shows a bar, each step with its state and how long it took, and under the
running step the line it is on now (the file being written, with a count).
The bar weighs each step by the time it takes on the reference machine
(`PACE_IMAGE` and `PACE_ONLINE` in `tui.rs`; the base system is most of an
install, so nine of twelve steps is not 75%), and inside a step that says
how far it is (copying the shared files: bytes) by that. Once a tenth of the
work and eight seconds are behind it, the machine's own pace so far gives
the time left, in whole minutes ("about 3 minutes left", "under a minute
left"); before that it shows none rather than a guess. A tool's tab or
escape sequence never reaches the console (the cursor would move and leave
text the interface never drew): a tab becomes a space, other control
characters go.
Enter opens the details: every command as it starts and every line it
prints (each file of the image, each package downloaded); Enter closes them.
Every line of every run also goes to `/run/simurvan/install.log` (the
details view keeps only the newest 400), each with its second, with no
control characters. A stopped install names that file, says what on the disk
changed, and offers R: the same plan again from its first step, without the
questions (step 1 releases what the stopped run left mounted or open and
removes an unfinished free-space install, ADR 0023). ISO E2E stops a real
install at the end of the base system (genfstab taken away), checks the log,
then presses R and installs. A password's hash never shows there (`openssl`'s output is not shown, an
argument after `-p` is masked). A stopped install shows its last lines
without asking. The details are not written to the install journal.

Unattended: `simurvan-install --answers FILE` (`DISK`, `USERNAME`,
`PASSWORD`, `HOSTNAME`, `TIMEZONE`, `KEYMAP`, and `ERASE` repeating `DISK`);
`--plan FILE` shows what it would do and changes nothing. Every install
writes its steps as JSON lines (ADR 0027) to `/run/simurvan/install.jsonl`,
kept as `/var/log/simurvan/install.jsonl` in the new system, and to the
virtio-serial port `org.simurvan.install.0` when a VM offers one: the ISO
end-to-end test decides on those events (`tests/e2e/check_events.py`). The ISO
end-to-end test drives the interface to its last screen (screenshots in the
`e2e/iso-<run>` branch, `shots/installer-*.png`), then installs unattended.

## A disk with an old system still active

An old LVM volume, RAID array or unlocked LUKS container on one disk, active
but not mounted, no longer makes the disk unavailable. *Where* names it in
amber ("erasing this disk stops it"), free space next to it is not offered,
and *Look again* lists "Stop ..." before the erase. Step 1 stops them
innermost first (`dmsetup remove`, `cryptsetup close`, `mdadm --stop`),
fails naming any that stays active, then wipes each old partition's
signatures before the disk's. A volume group or array that also uses another
disk is refused on both, each naming the other: stopping it would break the
other disk. Mounted volumes and active swap stay refused. ISO E2E builds LVM
inside an open LUKS container on the test disk and checks the erase stopped
both.

## Battery and BitLocker

The hardware report has a *power* line on laptops (on the charger, or on
battery with its charge). On battery under 30%, the typed confirmation does
not start the install: it asks for the charger and reads the battery again
at the next Enter (the unattended install refuses the same way). A
partition with a BitLocker signature is named on *Look again*: next to it,
how to suspend protection or keep the recovery key at hand; erasing it, that
its files are gone for good.

## Encryption by default, with a recovery key

*How* preselects encryption (ADR 0027 E); No is one key away. The
passphrase's key slot is LUKS2 with Argon2id, calibrated by cryptsetup on
this machine. A second key slot holds a recovery key: 8 groups of 6 digits
(about 159 bits, PBKDF2 since it needs no stretching), made from
`/dev/urandom`, written only to `/run/simurvan/recovery-key` on the live
system's tmpfs and passed to cryptsetup as a file, never on a command line,
in the journal, or in the install log. *Done* shows it once with how to use
it (typed at the passphrase prompt, dashes included); the unattended
install prints it. The dual-boot E2E opens the root with it, checks two key
slots and Argon2id, and checks no log holds it.

## Repair (R on Welcome)

R on *Welcome* repairs an installed Simurvan instead of installing one
(ADR 0027 D). It finds every partition labelled `Simurvan` (btrfs or
LUKS) with the `Simurvan EFI` partition of its disk, asks for the
passphrase or recovery key when it is encrypted (passed to cryptsetup as a
file, never on a command line), and mounts it at `/mnt` the way it boots
(`@`, its other subvolumes, the EFI partition at `/boot`). Then, each one
the installed system's own tool run through `arch-chroot`:

- back to the system as installed (`simurvan rollback --factory`);
- back to an earlier snapshot (`simurvan rollback N`), newest first;
- repair the boot loader (`simurvan boot limine-update`, then `config`);
- check the system (`simurvan doctor`);
- a shell with the system mounted at `/mnt`.

Going back is asked once more before it is done, and keeps the current
system. Every job's output is kept in `/run/simurvan/repair.log`. Esc closes
it (unmounted, LUKS closed). ISO E2E opens the system it just installed,
runs its doctor and the boot loader repair, lists its snapshots, closes it,
and checks nothing stays mounted.

## Wi-Fi joined on the ISO goes with the system

Networks joined on the live system with iwd (`/var/lib/iwd`: WPA-PSK with a
passphrase or the 64-hex key, and open networks; hidden kept) are written
as NetworkManager keyfiles into the new system
(`/etc/NetworkManager/system-connections`, mode 0600), so it is online at
its first start. Enterprise networks are left out. The install's journal
and log name only the networks, never a key. ISO E2E adds a network to iwd
before the installs and checks the new system's keyfile and the logs.

## Wi-Fi from the installer (W on Welcome)

W on *Welcome* lists the Wi-Fi networks the live system's iwd sees (over
D-Bus with `busctl --json`, strongest first, with bars, open or
passphrase, known or connected). Enter joins one; a passphrase (8 to 63
characters) is written to iwd's own profile (`/var/lib/iwd/<name>.psk`,
0600) and never put on a command line; a refused one is removed again.
The install needs no network, but the new system gets every network
joined here (see above). Enterprise and WEP networks are not joined here.
ISO E2E makes two `mac80211_hwsim` radios, turns one into an iwd access
point, joins it through the installer and checks the new system has it.
