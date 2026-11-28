# Packaging

callssh is installed as a pacman package, so pacman owns every file and
`pacman -Qkk callssh` can tell whether one changed.

| Path | What |
|---|---|
| `system/` | the installed tree, as it lands on disk (services, hook, snapper filter, Hyprland files, skel) |
| `packaging/stage.sh DESTDIR BIN` | the one definition of the layout: `system/` plus the binary, the shell, rendered themes, docs, and the sealed `MANIFEST.sha256` |
| `packaging/callssh/PKGBUILD` | the package, built from this checkout |
| `packaging/build-packages.sh OUT [--bin BIN]` | runs makepkg (as user `builder`) on Arch; used by CI, the ISO and `install.sh` |
| `tests/package_test.sh` | builds, installs, checks and removes the package (CI, Arch container) |

Installed paths: `/usr/bin/callssh`, `/usr/lib/callssh/`, `/usr/share/callssh/`,
`/usr/lib/systemd/system/callssh-*.service`,
`/usr/share/libalpm/hooks/95-callssh-boot-backup.hook`,
`/etc/snapper/filters/callssh.txt` (a backup file). Nothing under `/usr/local`.

The package enables `callssh-update-recover.service` itself: a system that
cannot finish an interrupted update is not safe to update.

Next (ADR 0004): a signed repository, `itscallssh/callssh-pkgs`, so systems
get this package and the pinned desktop packages from it.
