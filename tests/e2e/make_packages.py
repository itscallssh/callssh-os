#!/usr/bin/env python3
"""Build the tiny pacman packages the end-to-end test upgrades between.

e2e-canary owns /usr/bin/qs (the health check runs `qs --version`) and
/usr/share/e2e/version. Versions:

  1  the installed baseline
  2  a good upgrade; its install script also changes the initramfs, as a
     kernel upgrade would, so rollback must put the old one back
  3  a bad upgrade: qs no longer starts (health check must undo it)
  4  a bad upgrade: its install script deletes /boot/initramfs-linux.img
     (health check must undo it and put the kernel files back)
  5  an upgrade cut off by a power cut: its install script deletes the
     initramfs, says so in /run/e2e-in-scriptlet and hangs, so the test can
     cut the power while pacman is half done (recovery at the next boot
     must undo it)

Usage: make_packages.py OUT_DIR
"""

import io
import sys
import tarfile
import time
from pathlib import Path

QS_OK = "#!/bin/sh\necho \"qs (e2e canary) $(cat /usr/share/e2e/version)\"\n"
QS_BROKEN = "#!/bin/sh\necho 'qs: error while loading shared libraries: libQt6Core.so.6' >&2\nexit 127\n"

INSTALL = {
    2: "post_upgrade() {\n  printf '\\n# e2e v2 initramfs\\n' >> /boot/initramfs-linux.img\n}\n",
    4: "post_upgrade() {\n  rm -f /boot/initramfs-linux.img\n}\n",
    5: "post_upgrade() {\n  rm -f /boot/initramfs-linux.img\n  touch /run/e2e-in-scriptlet\n  sleep 3600\n}\n",
}


def add(tar: tarfile.TarFile, name: str, data: bytes, mode: int) -> None:
    info = tarfile.TarInfo(name)
    info.size = len(data)
    info.mode = mode
    info.mtime = int(time.time())
    info.uid = info.gid = 0
    info.uname = info.gname = "root"
    tar.addfile(info, io.BytesIO(data))


def dirent(tar: tarfile.TarFile, name: str) -> None:
    info = tarfile.TarInfo(name)
    info.type = tarfile.DIRTYPE
    info.mode = 0o755
    info.mtime = int(time.time())
    tar.addfile(info)


def build(out: Path, ver: int) -> Path:
    qs = QS_BROKEN if ver == 3 else QS_OK
    files = {
        "usr/bin/qs": (qs.encode(), 0o755),
        "usr/share/e2e/version": (f"{ver}\n".encode(), 0o644),
    }
    size = sum(len(d) for d, _ in files.values())
    pkginfo = (
        "pkgname = e2e-canary\n"
        "pkgbase = e2e-canary\n"
        f"pkgver = {ver}-1\n"
        "pkgdesc = callssh end-to-end test canary\n"
        "url = https://github.com/callssh/os\n"
        f"builddate = {int(time.time())}\n"
        "packager = callssh e2e\n"
        f"size = {size}\n"
        "arch = any\n"
        "license = GPL-3.0-only\n"
    )
    path = out / f"e2e-canary-{ver}-1-any.pkg.tar.gz"
    with tarfile.open(path, "w:gz", format=tarfile.GNU_FORMAT) as tar:
        add(tar, ".PKGINFO", pkginfo.encode(), 0o644)
        if ver in INSTALL:
            add(tar, ".INSTALL", INSTALL[ver].encode(), 0o644)
        for d in ["usr", "usr/bin", "usr/share", "usr/share/e2e"]:
            dirent(tar, d)
        for name, (data, mode) in files.items():
            add(tar, name, data, mode)
    return path


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    for v in (1, 2, 3, 4, 5):
        print(build(out, v))
    return 0


if __name__ == "__main__":
    sys.exit(main())
