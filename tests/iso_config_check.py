"""Check that the config written by archinstall-config is accepted by the
installed archinstall. Run on Arch with archinstall, as root, with a test
block device (a loop device is fine):

    python3 tests/iso_config_check.py /dev/loop0

Exit 0 when archinstall parses the config into the layout we expect.
"""

import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GEN = ROOT / "iso/profile/airootfs/usr/local/lib/simurvan/archinstall-config"
PKGS = ROOT / "installer/packages/base.txt"


def main() -> int:
    disk = sys.argv[1]
    out = Path(tempfile.mkdtemp())
    env = dict(os.environ, USERNAME="saman", PASSWORD_HASH="$6$salt$hash")
    subprocess.run(
        [sys.executable, str(GEN), disk, "simurvan", "Asia/Tehran", str(PKGS), str(out)],
        check=True, env=env,
    )
    cfg = json.loads((out / "config.json").read_text())
    creds = json.loads((out / "creds.json").read_text())
    assert oct((out / "creds.json").stat().st_mode & 0o777) == "0o600", "creds must be 0600"

    sys.argv = ["archinstall"]  # archinstall parses argv on import
    from archinstall.lib.args import ArchConfig, Arguments
    from archinstall.lib.models.device import DiskLayoutType, FilesystemType

    merged = {**cfg, **creds}
    conf = ArchConfig.from_config(merged, Arguments())
    dc = conf.disk_config
    assert dc is not None, "disk_config was dropped (device not found?)"
    assert dc.config_type == DiskLayoutType.Default
    mod = dc.device_modifications[0]
    assert str(mod.device_path) == disk and mod.wipe
    boot, root = mod.partitions
    assert boot.fs_type == FilesystemType.FAT32 and str(boot.mountpoint) == "/boot"
    assert root.fs_type == FilesystemType.BTRFS
    assert [str(s.name) for s in root.btrfs_subvols] == ["@", "@home", "@snapshots", "@log", "@pkg"]
    # Snapper is configured by simurvan-install itself (post_install):
    # archinstall 4.5 does not set it up for layouts read from a config file.
    assert conf.bootloader_config.bootloader.value == "Systemd-boot"
    assert conf.network_config.type.value == "nm"
    assert conf.profile_config.profile.name == "Minimal"
    assert conf.hostname == "simurvan" and conf.timezone == "Asia/Tehran"
    assert "hyprland" in conf.packages and "snapper" in conf.packages
    users = conf.auth_config.users
    assert len(users) == 1 and users[0].username == "saman" and users[0].sudo
    assert root.start + root.length <= mod.device.device_info.total_size, "root runs past disk end"
    print(f"ok: archinstall accepted the config for {disk} ({len(conf.packages)} packages)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
