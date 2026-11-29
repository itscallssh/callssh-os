# Packaging

`simurvan` is installed as a pacman package, so pacman owns every file and
`pacman -Qkk simurvan` can tell whether one changed.

| Path | What |
|---|---|
| `system/` | the installed tree, as it lands on disk (services, hook, snapper filter, Hyprland files, skel) |
| `packaging/stage.sh DESTDIR BIN` | the one definition of the layout: `system/` plus the binary, the shell, rendered themes, docs, and the sealed `MANIFEST.sha256` |
| `packaging/simurvan/PKGBUILD` | the package, built from this checkout |
| `packaging/build-packages.sh OUT [--bin BIN]` | runs makepkg (as user `builder`) on Arch; used by CI, the ISO and `install.sh` |
| `packaging/build-aarch64.sh WORK OUT [--quickshell]` | builds the same packages for aarch64 inside an Arch root made only from the pinned copy (ADR 0018); used by the aarch64 Packages workflow |
| `tests/package_test.sh` | builds, installs, checks and removes the package (CI, Arch container) |

Installed paths: `/usr/bin/simurvan`, `/usr/lib/simurvan/`, `/usr/share/simurvan/`,
`/usr/lib/systemd/system/simurvan-*.service`,
`/usr/share/libalpm/hooks/95-simurvan-boot-backup.hook`,
`/etc/snapper/filters/simurvan.txt` (a backup file). Nothing under `/usr/local`.

The package enables `simurvan-update-recover.service` itself: a system that
cannot finish an interrupted update is not safe to update.

Installed systems get this package from the signed repository
`simurlabs/pkgs` (`packaging/repo.conf`): the ISO installer and
`install.sh` install `simurvan-keyring` and add the `[simurvan]` section in
front of the Arch repositories with `packaging/pacman-repo.sh`, so the next
`simurvan update` takes `simurvan` from it. Next (ADR 0004): the pinned desktop
packages in the same repository.
