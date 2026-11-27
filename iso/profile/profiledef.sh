#!/usr/bin/env bash
# shellcheck disable=SC2034
# archiso profile for the callssh OS live/installer ISO.
# Based on archiso's releng profile (tested with archiso 92); build.sh copies
# releng and overlays this directory on top of it.

iso_name="callssh"
iso_label="CALLSSH_$(date --date="@${SOURCE_DATE_EPOCH:-$(date +%s)}" +%Y%m)"
iso_publisher="callssh OS <https://github.com/callssh/os>"
iso_application="callssh OS installer"
iso_version="$(date --date="@${SOURCE_DATE_EPOCH:-$(date +%s)}" +%Y.%m.%d)"
install_dir="arch"
buildmodes=('iso')
bootmodes=('bios.syslinux'
           'uefi.systemd-boot')
arch="x86_64"
pacman_conf="pacman.conf"
airootfs_image_type="squashfs"
airootfs_image_tool_options=('-comp' 'xz' '-Xbcj' 'x86' '-b' '1M' '-Xdict-size' '1M')
file_permissions=(
  ["/etc/shadow"]="0:0:400"
  ["/root"]="0:0:750"
  ["/root/.automated_script.sh"]="0:0:755"
  ["/root/.gnupg"]="0:0:700"
  ["/usr/local/bin/choose-mirror"]="0:0:755"
  ["/usr/local/bin/Installation_guide"]="0:0:755"
  ["/usr/local/bin/livecd-sound"]="0:0:755"
  ["/usr/local/bin/callssh"]="0:0:755"
  ["/usr/local/bin/callssh-install"]="0:0:755"
  ["/usr/local/lib/callssh/archinstall-config"]="0:0:755"
)
