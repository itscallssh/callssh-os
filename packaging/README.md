# Packaging

`simurvan` is installed as a pacman package, so pacman owns every file and
`pacman -Qkk simurvan` can tell whether one changed.

| Path | What |
|---|---|
| `system/` | the installed tree, as it lands on disk (services, hook, snapper filter, Hyprland files, skel) |
| `packaging/stage.sh DESTDIR BIN` | the one definition of the layout: `system/` plus the binary, the shell, rendered themes, docs, and the sealed `MANIFEST.sha256` |
| `packaging/simurvan/PKGBUILD` | the package, built from this checkout |
| `packaging/build-packages.sh OUT [--bin BIN] [--quickshell] [--hyprland] [--nvidia-580xx]` | runs makepkg (as user `builder`) on Arch; used by CI, the ISO and `install.sh` |
| `packaging/quickshell/PKGBUILD` | Quickshell built against the snapshot's Qt (ADR 0015) |
| `packaging/hyprland/PKGBUILD` | Hyprland with Simurvan's vmwgfx handle release (ADR 0038): the patch, its header, x86_64; `tests/hyprland_patch_test.sh` checks them |
| `packaging/nvidia-580xx-utils/PKGBUILD`, `packaging/nvidia-580xx/PKGBUILD` | NVIDIA's 580 legacy driver for Maxwell, Pascal and Volta (ADR 0042 H2b): its user space, and its kernel modules built for the snapshot's exact `linux` (`_linux`, followed by `move-snapshot.sh`); x86_64; `tests/nvidia_580xx_test.sh` checks them. Not built by the Packages workflow yet (not free software: the Codeberg mirror's terms and quota come first) |
| `packaging/build-aarch64.sh WORK OUT [--quickshell]` | builds the same packages for aarch64 inside an Arch root made only from the pinned copy (ADR 0018); used by the aarch64 Packages workflow |
| `tests/package_test.sh` | builds, installs, checks and removes the package (CI, Arch container) |

Installed paths (ADR 0028): everything Simurvan owns is under
`/usr/share/simurvan/`, by purpose: `bin/` (greeter, session, firstboot,
setup-user, console-font, pacman-fetch, pacman-repo, apps-online, open-app; mode 755), `config/`
(greetd.toml, repo.conf), `hypr/` (the desktop's sections and their loader
`layers.lua`), `greeter/`, `shell/`, `themes/`, `boot/`, `fonts/`, `skel/`,
all sealed by `MANIFEST.sha256`. Outside it, only what another tool reads in
its own place: `/usr/bin/simurvan`, `/usr/lib/systemd/{system,user}/`
units and drop-ins, `/usr/share/libalpm/hooks/*simurvan*.hook`, real copies
of the boot screen in `/usr/share/plymouth/themes/simurvan/` and of the
console fonts in `/usr/share/kbd/consolefonts/` (mkinitcpio copies them into
the initramfs, where a link could dangle; doctor compares each copy with
its source), `/etc/fonts/local.conf` and `/etc/snapper/filters/simurvan.txt`
(backup files), the license and docs. `/usr/lib/simurvan/` holds only
links into `bin/` and `config/` for one transition, so an existing install
keeps working while it updates; `stage.sh` refuses a dangling one. Nothing
under `/usr/local`.

The package enables `simurvan-update-recover.service` itself: a system that
cannot finish an interrupted update is not safe to update.

Installed systems get this package from the signed repository
`simurlabs/pkgs` (`packaging/repo.conf`): the ISO installer and
`install.sh` install `simurvan-keyring` and add the `[simurvan]` section in
front of the Arch repositories with `packaging/pacman-repo.sh`, so the next
`simurvan update` takes `simurvan` from it. Next (ADR 0004): the pinned desktop
packages in the same repository.
