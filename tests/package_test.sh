#!/usr/bin/env bash
# Build the simurvan package with makepkg, install it, and check it. Runs as
# root on Arch Linux (CI: the archlinux container). Changes the machine:
# never run it on yours.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    local log
    log=$(mktemp)
    if "$@" >"$log" 2>&1; then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"
        tail -n 15 "$log" | sed 's/^/    | /'
    fi
    rm -f "$log"
}

((EUID == 0)) || { echo "run as root" >&2; exit 2; }
out=$(mktemp -d)
# The archlinux container image skips docs (NoExtract = usr/share/doc/*
# ...); a real system installs them, so the test does too.
sed -i -E 's/^[[:space:]]*NoExtract/#&/' /etc/pacman.conf
pacman -S --needed --noconfirm snapper btrfs-progs pacman-contrib fakeroot >/dev/null
"$ROOT/packaging/build-packages.sh" "$out" || { echo "FAIL build"; exit 1; }
pkg=$(compgen -G "$out/simurvan-[0-9]*.pkg.tar.*" | head -n1)
snap=$(compgen -G "$out/simurvan-snapshot-*.pkg.tar.*" | head -n1)
check "a package was built" test -n "$pkg"
# installer/install.sh builds only the keyring (no Rust) to trust the repository.
konly=$(mktemp -d)
check "--only simurvan-keyring builds it" bash "$ROOT/packaging/build-packages.sh" "$konly" --only simurvan-keyring
check "and nothing else" bash -c "ls '$konly' | grep -v '\.sig\$' | grep -qvx 'simurvan-keyring-.*' && exit 1; compgen -G '$konly/simurvan-keyring-*.pkg.tar.*' >/dev/null"
# The snapshot package: the testing date from snapshot.conf, as its version
# and in its server list.
# shellcheck source=../packaging/snapshot.conf
source "$ROOT/packaging/snapshot.conf"
check "the snapshot package was built" test -n "$snap"
check "its version is the snapshot date" bash -c "[[ \$(basename '$snap') == simurvan-snapshot-${SNAPSHOT//\//.}-[0-9]*-any.pkg.tar.* ]]"
check "it installs (simurvan depends on it)" pacman -U --noconfirm "$snap"
check "its list names the archive for that day" grep -qxF "Server = $ARCHIVE_URL/$SNAPSHOT/\$repo/os/\$arch" /etc/pacman.d/simurvan-archive
check "the live mirrors serve package files only" bash -c "[[ \$(grep -c '^CacheServer = https://.*/\\\$repo/os/\\\$arch\$' /etc/pacman.d/simurvan-archive) == $(wc -w <<<"$PACKAGE_CACHES") ]] && ! grep -E '^Server' /etc/pacman.d/simurvan-archive | grep -v '/$SNAPSHOT/'"
check "and nothing else" bash -c "[[ \$(grep -c '^Server' /etc/pacman.d/simurvan-archive) == $((1 + $(wc -w <<<"$ARCHIVE_MIRRORS"))) ]]"
# aarch64 (ADR 0018): the copy's releases for the same date, the tags
# aarch64-snapshot.sh publishes, on the repository host and its mirrors.
# shellcheck source=../packaging/repo.conf
source "$ROOT/packaging/repo.conf"
for r in core extra; do
    check "its aarch64 $r list names the copy's release for that day" grep -qxF "Server = $REPO_URL/$(bash "$ROOT/packaging/aarch64-snapshot.sh" tag "$r")" "/etc/pacman.d/simurvan-aarch64-$r"
    check "and one server per host" bash -c "[[ \$(grep -c '^Server' /etc/pacman.d/simurvan-aarch64-$r) == $((1 + $(wc -w <<<"$REPO_MIRRORS"))) ]]"
done
check "the lock is for that day" grep -qxF "date=$SNAPSHOT" "$ROOT/packaging/aarch64.lock"
check "it installs" pacman -U --noconfirm "$pkg"
check "pacman owns /usr/bin/simurvan" bash -c 'pacman -Qqo /usr/bin/simurvan | grep -qx simurvan'
qkk=$(pacman -Qkk simurvan 2>&1)
check "every file is as packaged" pacman -Qkk simurvan || true
grep -q 'simurvan: [0-9]* total files, 0 altered files' <<<"$qkk" || printf '%s\n' "$qkk"
for f in /usr/lib/systemd/system/simurvan-update-recover.service \
    /usr/lib/systemd/system/simurvan-boot-check.service \
    /usr/share/libalpm/hooks/96-simurvan-limine.hook \
    /usr/lib/systemd/system/simurvan-firstboot.service \
    /usr/share/libalpm/hooks/95-simurvan-boot-backup.hook \
    /usr/share/libalpm/hooks/00-simurvan-modules-save.hook \
    /usr/share/libalpm/hooks/94-simurvan-modules-restore.hook \
    /etc/snapper/filters/simurvan.txt \
    /usr/lib/simurvan/greeter /usr/lib/simurvan/session /usr/lib/simurvan/pacman-fetch \
    /usr/share/simurvan/greetd.toml /usr/share/simurvan/hypr/greeter.lua \
    /usr/share/simurvan/shell/greeter.qml /usr/share/simurvan/shell/components/Light.qml \
    /usr/lib/systemd/system/greetd.service.d/simurvan.conf \
    /usr/lib/simurvan/setup-user /usr/lib/simurvan/firstboot \
    /usr/share/simurvan/hypr/simurvan.lua /usr/share/simurvan/shell/shell.qml \
    /usr/share/simurvan/themes/chini.json /usr/share/simurvan/themes/lajvard.json \
    /usr/share/simurvan/skel/hypr/hyprland.lua /usr/share/simurvan/boot/limine.png; do
    check "ships $f" test -f "$f"
done
check "setup-user is executable" test -x /usr/lib/simurvan/setup-user
check "the login launcher and session are executable" test -x /usr/lib/simurvan/greeter -a -x /usr/lib/simurvan/session
check "ships the pacman.conf section writer" test -x /usr/lib/simurvan/pacman-repo.sh
check "with its repo.conf" test -f /usr/lib/simurvan/repo.conf
check "the recovery service is enabled" test -L /etc/systemd/system/multi-user.target.wants/simurvan-update-recover.service
check "the boot check is enabled (ADR 0021)" test -L /etc/systemd/system/multi-user.target.wants/simurvan-boot-check.service
check "the hook runs the packaged binary" grep -qx 'Exec = /usr/bin/simurvan boot backup' /usr/share/libalpm/hooks/95-simurvan-boot-backup.hook
check "the modules hooks run the packaged binary" bash -c 'grep -qx "Exec = /usr/bin/simurvan boot modules-save" /usr/share/libalpm/hooks/00-simurvan-modules-save.hook && grep -qx AbortOnFail /usr/share/libalpm/hooks/00-simurvan-modules-save.hook && grep -qx "Exec = /usr/bin/simurvan boot modules-restore" /usr/share/libalpm/hooks/94-simurvan-modules-restore.hook'
check "the sealed files match their manifest" bash -c 'cd /usr/share/simurvan && sha256sum -c --quiet MANIFEST.sha256'
check "the manifest does not list itself" bash -c '! grep -q MANIFEST /usr/share/simurvan/MANIFEST.sha256'
check "nothing under /usr/local" bash -c '! pacman -Qlq simurvan | grep -q "^/usr/local"'
check "the binary runs" simurvan --version
# The keyring package: pacman trusts the repository key after installing it.
# shellcheck source=../packaging/repo.conf
source "$ROOT/packaging/repo.conf"
kr=$(compgen -G "$out/simurvan-keyring-*.pkg.tar.*" | head -n1)
check "the keyring package was built" test -n "$kr"
check "it installs" pacman -U --noconfirm "$kr"
check "pacman trusts the repository key" bash -c "gpg --homedir /etc/pacman.d/gnupg --with-colons --list-keys $REPO_KEY_FPR | awk -F: '\$1 == \"pub\" { exit !(\$2 == \"f\" || \$2 == \"u\") }'"
check "the key on disk is the one repo.conf names" bash -c "gpg --show-keys --with-colons /usr/share/pacman/keyrings/simurvan.gpg | grep -qx 'fpr:::::::::$REPO_KEY_FPR:'"
check "the keyring records when the key expires" bash -c "[[ \$(cat /usr/share/pacman/keyrings/simurvan.expires) =~ ^[0-9]+$ ]]"
# An upgrade rewrites an existing [simurvan] section to the package's
# repo.conf (here: a hand-written one).
cp /etc/pacman.conf "$out/pacman.conf.orig"
sed -i 's|^\[core\]$|[simurvan]\nSigLevel = Required DatabaseRequired\nServer = https://example.invalid/testing\n\n[core]|' /etc/pacman.conf
check "reinstall (post_upgrade)" pacman -U --noconfirm "$pkg"
check "the section is now the managed one" grep -q '^# BEGIN simurvan repository' /etc/pacman.conf
check "pointing at repo.conf's server" bash -c "! grep -q example.invalid /etc/pacman.conf"
check "and Arch's repositories at the snapshot" bash -c "[[ \$(sed -n '/^\[core\]/,/^\[/p' /etc/pacman.conf | grep -c '^Include = /etc/pacman.d/simurvan-archive') == 1 ]]"
# Arch alone, from the snapshot, with a database of its own: syncing
# [simurvan] here would need the published key in this container's pacman
# keyring, which is not what this checks (iso-e2e syncs it on a real install).
mkdir -p "$out/db"
printf '[options]\nArchitecture = auto\nSigLevel = Required DatabaseOptional\n\n[core]\nInclude = /etc/pacman.d/simurvan-archive\n\n[extra]\nInclude = /etc/pacman.d/simurvan-archive\n' >"$out/arch.conf"
check "pacman syncs Arch from the snapshot" pacman --config "$out/arch.conf" --dbpath "$out/db" -Sy
check "and finds hyprland in it" pacman --config "$out/arch.conf" --dbpath "$out/db" -Si hyprland
mkdir -p /etc/simurvan && echo 'REPO_CHANNEL=stable' >/etc/simurvan/repo.conf
check "reinstall with a chosen channel" pacman -U --noconfirm "$pkg"
check "the chosen channel is kept" grep -q '^Server = .*/stable$' /etc/pacman.conf
rm -f /etc/simurvan/repo.conf
cp "$out/pacman.conf.orig" /etc/pacman.conf
check "it removes cleanly" pacman -R --noconfirm simurvan simurvan-snapshot
check "the service link went with it" test ! -e /etc/systemd/system/multi-user.target.wants/simurvan-update-recover.service
rm -rf -- "$out"
echo "$PASS passed, $FAIL failed"
((FAIL == 0))
