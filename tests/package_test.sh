#!/usr/bin/env bash
# Build the callssh package with makepkg, install it, and check it. Runs as
# root on Arch Linux (CI: the archlinux container). Changes the machine:
# never run it on yours.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"
    fi
}

((EUID == 0)) || { echo "run as root" >&2; exit 2; }
out=$(mktemp -d)
# The archlinux container image skips docs (NoExtract = usr/share/doc/*
# ...); a real system installs them, so the test does too.
sed -i -E 's/^[[:space:]]*NoExtract/#&/' /etc/pacman.conf
pacman -S --needed --noconfirm snapper btrfs-progs pacman-contrib fakeroot >/dev/null
"$ROOT/packaging/build-packages.sh" "$out" || { echo "FAIL build"; exit 1; }
pkg=$(compgen -G "$out/callssh-[0-9]*.pkg.tar.*" | head -n1)
check "a package was built" test -n "$pkg"
check "it installs" pacman -U --noconfirm "$pkg"
check "pacman owns /usr/bin/callssh" bash -c 'pacman -Qqo /usr/bin/callssh | grep -qx callssh'
qkk=$(pacman -Qkk callssh 2>&1)
check "every file is as packaged" pacman -Qkk callssh || true
grep -q 'callssh: [0-9]* total files, 0 altered files' <<<"$qkk" || printf '%s\n' "$qkk"
for f in /usr/lib/systemd/system/callssh-update-recover.service \
    /usr/lib/systemd/system/callssh-firstboot.service \
    /usr/share/libalpm/hooks/95-callssh-boot-backup.hook \
    /etc/snapper/filters/callssh.txt \
    /usr/lib/callssh/setup-user /usr/lib/callssh/firstboot \
    /usr/share/callssh/hypr/callssh.lua /usr/share/callssh/shell/shell.qml \
    /usr/share/callssh/themes/chini.json /usr/share/callssh/themes/lajvard.json \
    /usr/share/callssh/skel/hypr/hyprland.lua; do
    check "ships $f" test -f "$f"
done
check "setup-user is executable" test -x /usr/lib/callssh/setup-user
check "ships the pacman.conf section writer" test -x /usr/lib/callssh/pacman-repo.sh
check "with its repo.conf" test -f /usr/lib/callssh/repo.conf
check "the recovery service is enabled" test -L /etc/systemd/system/multi-user.target.wants/callssh-update-recover.service
check "the hook runs the packaged binary" grep -qx 'Exec = /usr/bin/callssh boot backup' /usr/share/libalpm/hooks/95-callssh-boot-backup.hook
check "the sealed files match their manifest" bash -c 'cd /usr/share/callssh && sha256sum -c --quiet MANIFEST.sha256'
check "the manifest does not list itself" bash -c '! grep -q MANIFEST /usr/share/callssh/MANIFEST.sha256'
check "nothing under /usr/local" bash -c '! pacman -Qlq callssh | grep -q "^/usr/local"'
check "the binary runs" callssh --version
# The keyring package: pacman trusts the repository key after installing it.
# shellcheck source=../packaging/repo.conf
source "$ROOT/packaging/repo.conf"
kr=$(compgen -G "$out/callssh-keyring-*.pkg.tar.*" | head -n1)
check "the keyring package was built" test -n "$kr"
check "it installs" pacman -U --noconfirm "$kr"
check "pacman trusts the repository key" bash -c "gpg --homedir /etc/pacman.d/gnupg --with-colons --list-keys $REPO_KEY_FPR | awk -F: '\$1 == \"pub\" { exit !(\$2 == \"f\" || \$2 == \"u\") }'"
check "the key on disk is the one repo.conf names" bash -c "gpg --show-keys --with-colons /usr/share/pacman/keyrings/callssh.gpg | grep -qx 'fpr:::::::::$REPO_KEY_FPR:'"
check "the keyring records when the key expires" bash -c "[[ \$(cat /usr/share/pacman/keyrings/callssh.expires) =~ ^[0-9]+$ ]]"
# An upgrade rewrites an existing [callssh] section to the package's
# repo.conf (here: the unmarked one an earlier installer wrote).
cp /etc/pacman.conf "$out/pacman.conf.orig"
sed -i 's|^\[core\]$|# callssh OS packages, signed (key: callssh-keyring). Added by the callssh\n# installer, in front of the Arch repositories so its packages win.\n[callssh]\nSigLevel = Required DatabaseRequired\nServer = https://example.invalid/testing\n\n[core]|' /etc/pacman.conf
check "reinstall (post_upgrade)" pacman -U --noconfirm "$pkg"
check "the section is now the managed one" grep -q '^# BEGIN callssh repository' /etc/pacman.conf
check "pointing at repo.conf's server" bash -c "! grep -q example.invalid /etc/pacman.conf"
mkdir -p /etc/callssh && echo 'REPO_CHANNEL=stable' >/etc/callssh/repo.conf
check "reinstall with a chosen channel" pacman -U --noconfirm "$pkg"
check "the chosen channel is kept" grep -q '^Server = .*/stable$' /etc/pacman.conf
rm -f /etc/callssh/repo.conf
cp "$out/pacman.conf.orig" /etc/pacman.conf
check "it removes cleanly" pacman -R --noconfirm callssh
check "the service link went with it" test ! -e /etc/systemd/system/multi-user.target.wants/callssh-update-recover.service
rm -rf -- "$out"
echo "$PASS passed, $FAIL failed"
((FAIL == 0))
