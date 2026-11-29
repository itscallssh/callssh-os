#!/usr/bin/env bash
# Tests for the ISO scripts that run anywhere (no Arch, no root needed).
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
INSTALL="$ROOT/iso/profile/airootfs/usr/local/bin/simurvan-install"
GEN="$ROOT/iso/profile/airootfs/usr/local/lib/simurvan/archinstall-config"
PASS=0 FAIL=0

expect() { # expect <status> <name> <cmd...>
    local want=$1 name=$2 got
    shift 2
    "$@" >/dev/null 2>&1
    got=$?
    if ((got == want)); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s: want %d, got %d\n' "$name" "$want" "$got"
    fi
}

expect 0 "install --help" bash "$INSTALL" --help
expect 2 "install rejects unknown flags" bash "$INSTALL" --wipe-everything
expect 2 "install --answers needs a file" bash "$INSTALL" --answers
if ((EUID != 0)); then
    expect 1 "install refuses without root" bash "$INSTALL" --dry-run
fi

# archinstall-config with a fake /sys/block
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
mk_disk() { # mk_disk <name> <bytes>
    mkdir -p "$tmp/sys/$1/queue"
    echo 512 >"$tmp/sys/$1/queue/logical_block_size"
    echo $(($2 / 512)) >"$tmp/sys/$1/size"
}
mk_disk vda $((40 * 1024 ** 3))
mk_disk vdb $((10 * 1024 ** 3))
# shellcheck disable=SC2016  # a literal hash, not an expansion
gen() { SIMURVAN_SYS_BLOCK="$tmp/sys" USERNAME=saman PASSWORD_HASH='$6$s$h' \
    python3 "$GEN" "/dev/$1" simurvan Asia/Tehran "$ROOT/installer/packages/base.txt" "$tmp/out-$1"; }

expect 0 "config for a 40 GiB disk" gen vda
expect 1 "refuses a disk under 20 GiB" gen vdb
expect 2 "needs credentials in the environment" \
    env SIMURVAN_SYS_BLOCK="$tmp/sys" python3 "$GEN" /dev/vda h UTC "$ROOT/installer/packages/base.txt" "$tmp/x"
expect 0 "creds file is 0600" test "$(stat -c %a "$tmp/out-vda/creds.json")" = 600
# shellcheck disable=SC2016
expect 1 "password hash is not in the config" grep -q '\$6\$s\$h' "$tmp/out-vda/config.json"
expect 0 "partitions end inside the disk" python3 - "$tmp/out-vda/config.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
parts = c["disk_config"]["device_modifications"][0]["partitions"]
end = max(p["start"]["value"] + p["size"]["value"] for p in parts)
sys.exit(0 if end <= 40 * 1024**3 - 1024**2 else 1)
PY

# packaging/pacman-repo.sh: the [simurvan] section the ISO installer and
# install.sh add to the new system's pacman.conf.
REPOSH="$ROOT/packaging/pacman-repo.sh"
export SIMURVAN_REPO_LOCAL_CONF=/nonexistent  # this machine's own choices must not leak into the test
pc="$tmp/pacman.conf"
printf '[options]\nArchitecture = auto\n\n#[core-testing]\n#Include = /etc/pacman.d/mirrorlist\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n\n[extra]\nInclude = /etc/pacman.d/mirrorlist\n' >"$pc"
chmod 640 "$pc"
expect 0 "pacman-repo adds the section" bash "$REPOSH" "$pc"
first_repo() { awk '/^[[:space:]]*\[[^]]+\][[:space:]]*$/ && !/^[[:space:]]*\[options\]/ { print; exit }' "$1"; }
expect 0 "it is the first repository" test "$(first_repo "$pc")" = "[simurvan]"
expect 0 "signatures required" grep -qx 'SigLevel = Required DatabaseRequired' "$pc"
expect 0 "it points at the channel in repo.conf" grep -qx "Server = $(. "$ROOT/packaging/repo.conf"; printf '%s/%s' "$REPO_URL" "$REPO_CHANNEL")" "$pc"
expect 0 "Arch repositories kept" grep -qx '\[extra\]' "$pc"
expect 0 "the file mode is kept" test "$(stat -c %a "$pc")" = 640
cp "$pc" "$tmp/pacman.conf.once"
expect 0 "a second run succeeds" bash "$REPOSH" "$pc"
expect 0 "and changes nothing" cmp -s "$pc" "$tmp/pacman.conf.once"
expect 0 "no temp file left" test -z "$(find "$tmp" -maxdepth 1 -name 'pacman.conf.simurvan.*')"
printf '[options]\n\n[core-testing]\nInclude = x\n\n[core]\nInclude = x\n' >"$tmp/pt.conf"
bash "$REPOSH" "$tmp/pt.conf" >/dev/null 2>&1
expect 0 "in front of enabled testing repositories too" test "$(first_repo "$tmp/pt.conf")" = "[simurvan]"
printf '[options]\n' >"$tmp/nocore.conf"
expect 1 "refuses a pacman.conf without [core]" bash "$REPOSH" "$tmp/nocore.conf"
expect 0 "and leaves it alone" test "$(cat "$tmp/nocore.conf")" = "[options]"
bash "$REPOSH" --channel stable "$pc" >/dev/null
expect 0 "a channel change rewrites the section" grep -q '^Server = .*/stable$' "$pc"
expect 0 "and keeps one [simurvan]" test "$(grep -c '^\[simurvan\]$' "$pc")" = 1
expect 1 "with no testing server left" grep -q '^Server = .*/testing$' "$pc"
expect 0 "and still first" test "$(first_repo "$pc")" = "[simurvan]"
# A hand-written [simurvan] section is replaced by the marked one.
printf '[options]\n\n[simurvan]\nSigLevel = Required DatabaseRequired\nServer = https://example.invalid/testing\n\n[core]\nInclude = x\n' >"$tmp/old.conf"
bash "$REPOSH" "$tmp/old.conf" >/dev/null
expect 0 "a hand-written section is replaced" grep -q '^# BEGIN simurvan repository' "$tmp/old.conf"
expect 0 "only once" test "$(grep -c '^\[simurvan\]$' "$tmp/old.conf")" = 1
expect 1 "with its old server gone" grep -q 'example.invalid' "$tmp/old.conf"
# Arch's repositories follow the dated snapshot only while its list exists.
mkdir -p "$tmp/root/etc/pacman.d"
printf '[options]\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n\n[extra]\nInclude = /etc/pacman.d/mirrorlist\n\n#[multilib]\n#Include = /etc/pacman.d/mirrorlist\n\n[mine]\nInclude = /etc/pacman.d/mirrorlist\n' >"$tmp/root/etc/pacman.conf"
bash "$REPOSH" "$tmp/root/etc/pacman.conf" >/dev/null
expect 1 "no snapshot list: Arch stays on the mirrorlist" grep -q 'simurvan-archive' "$tmp/root/etc/pacman.conf"
# shellcheck disable=SC2016  # $repo and $arch are pacman's
printf 'Server = https://archive.archlinux.org/repos/2026/11/28/$repo/os/$arch\n' >"$tmp/root/etc/pacman.d/simurvan-archive"
bash "$REPOSH" "$tmp/root/etc/pacman.conf" >/dev/null
expect 0 "with the list, [core] and [extra] read the snapshot" test "$(grep -c '^Include = /etc/pacman.d/simurvan-archive$' "$tmp/root/etc/pacman.conf")" = 2
expect 0 "a commented [multilib] is left alone" grep -qx '#Include = /etc/pacman.d/mirrorlist' "$tmp/root/etc/pacman.conf"
expect 0 "other repositories are left alone" bash -c "sed -n '/^\[mine\]/,\$p' '$tmp/root/etc/pacman.conf' | grep -qx 'Include = /etc/pacman.d/mirrorlist'"
rm "$tmp/root/etc/pacman.d/simurvan-archive"
bash "$REPOSH" "$tmp/root/etc/pacman.conf" >/dev/null
expect 1 "the list gone: back to the mirrorlist, pacman still works" grep -q 'simurvan-archive' "$tmp/root/etc/pacman.conf"
expect 1 "needs a file" bash "$REPOSH"
expect 0 "--print" bash "$REPOSH" --print

# setup-user: needs a simurvan binary (SIMURVAN_BIN, or simurvan on PATH).
SETUP="$ROOT/system/usr/lib/simurvan/setup-user"
BIN=${SIMURVAN_BIN:-$(command -v simurvan || true)}
if [[ -n $BIN && -x $BIN ]]; then
    h="$tmp/home"
    mkdir -p "$h/bin"
    ln -sf "$BIN" "$h/bin/simurvan"
    su_run() { env -i HOME="$h" PATH="$h/bin:/usr/bin:/bin" XDG_CONFIG_HOME="$h/.config" \
        SIMURVAN_SKEL="$ROOT/system/usr/share/simurvan/skel" SIMURVAN_THEME="${1:-chini}" bash "$SETUP"; }
    c="$h/.config"
    # An old install: mako and fuzzel configs written whole by simurvan.
    mkdir -p "$c/mako" "$c/fuzzel"
    # shellcheck disable=SC2016  # literal backticks, as simurvan writes them
    printf '# Generated by `simurvan theme render mako --theme chini`. Do not edit;\nwidth=1\n' >"$c/mako/config"
    # shellcheck disable=SC2016
    printf '[main]\nfont=x\n# Generated by `simurvan theme render fuzzel --theme chini`. Do not edit;\n' >"$c/fuzzel/fuzzel.ini"
    expect 0 "setup-user runs" su_run chini
    expect 0 "old generated mako config kept as .bak" test -f "$c/mako/config.bak"
    expect 0 "mako config includes the theme" grep -qx 'include=~/.config/mako/simurvan-theme' "$c/mako/config"
    expect 0 "fuzzel config includes the theme" grep -qx 'include=~/.config/fuzzel/simurvan-theme.ini' "$c/fuzzel/fuzzel.ini"
    expect 0 "mako theme has do-not-disturb" grep -qx '\[mode=do-not-disturb\]' "$c/mako/simurvan-theme"
    echo "# mine" >>"$c/mako/config"
    expect 0 "setup-user runs again" su_run lajvard
    expect 0 "user edits survive a rerun" grep -qx '# mine' "$c/mako/config"
    expect 0 "a theme change reaches mako" grep -q 'theme lajvard' "$c/mako/simurvan-theme"
    expect 0 "desktop start added once" test "$(grep -c 'simurvan: start desktop' "$h/.bash_profile")" = 1
else
    echo "skip: setup-user tests (no simurvan binary; set SIMURVAN_BIN)" >&2
fi

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
