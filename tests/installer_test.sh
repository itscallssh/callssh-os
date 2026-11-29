#!/usr/bin/env bash
# Unit tests for the installer's read-only and bookkeeping logic.
# Runs anywhere (no Arch needed): every check reads a fake root.
set -Euo pipefail

ROOT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT

export NO_COLOR=1
export SIMURVAN_ROOT="$TMP/root"
export SIMURVAN_STATE_DIR="$TMP/state"
# shellcheck source=../installer/install.sh
source "$ROOT_DIR/installer/install.sh"
set +e  # the installer enables errexit; tests check statuses themselves
trap - ERR

PASS=0 FAIL=0
expect() { # expect <0|1> <description> <command...>
    local want=$1 desc=$2
    shift 2
    "$@" >/dev/null 2>&1
    local got=$?
    ((got != 0)) && got=1
    if ((got == want)); then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL: %s (want %s, got %s)\n' "$desc" "$want" "$got"
    fi
}

mk_root() {
    rm -rf -- "$SIMURVAN_ROOT"
    mkdir -p "$SIMURVAN_ROOT/etc" "$SIMURVAN_ROOT/proc/self" "$SIMURVAN_ROOT/sys/firmware/efi"
    printf 'NAME="Arch Linux"\nID=arch\n' >"$SIMURVAN_ROOT/etc/os-release"
    printf '/dev/sda2 / btrfs rw,subvol=/@ 0 0\n' >"$SIMURVAN_ROOT/proc/self/mounts"
}

# --- os ---
mk_root
expect 0 "arch passes" preflight_os
printf 'ID="ubuntu"\n' >"$SIMURVAN_ROOT/etc/os-release"
expect 1 "ubuntu fails" preflight_os
printf 'ID=endeavouros\nID_LIKE=arch\n' >"$SIMURVAN_ROOT/etc/os-release"
expect 1 "derivatives fail in the installer" preflight_os
rm "$SIMURVAN_ROOT/etc/os-release"
expect 1 "missing os-release fails" preflight_os

# --- uefi ---
mk_root
expect 0 "uefi passes" preflight_uefi
rmdir "$SIMURVAN_ROOT/sys/firmware/efi"
expect 1 "bios fails" preflight_uefi

# --- root fs ---
mk_root
expect 0 "btrfs root passes" preflight_root_fs
printf 'rootfs / rootfs rw 0 0\n/dev/sda2 / ext4 rw 0 0\n' >"$SIMURVAN_ROOT/proc/self/mounts"
expect 1 "ext4 root fails" preflight_root_fs
printf 'rootfs / rootfs rw 0 0\n/dev/sda2 / btrfs rw 0 0\n' >"$SIMURVAN_ROOT/proc/self/mounts"
expect 0 "last / entry wins" preflight_root_fs
printf 'proc /proc proc rw 0 0\n' >"$SIMURVAN_ROOT/proc/self/mounts"
expect 1 "no / entry fails" preflight_root_fs

# --- package list ---
pkg_line=$(read_packages | tr '\n' ' ')
expect 0 "package list has snapper" grep -q 'snapper ' <<<"$pkg_line"
expect 1 "package list has no comments" grep -q '#' <<<"$pkg_line"

# --- step runner ---
COUNT=0
count_step() { COUNT=$((COUNT + 1)); }
failing_step() { return 1; }
DRY_RUN=0
run_step demo count_step "demo" >/dev/null
run_step demo count_step "demo" >/dev/null
expect 0 "a done step runs exactly once" test "$COUNT" -eq 1
expect 1 "a failing step reports failure" run_step bad failing_step "bad"
expect 1 "a failing step is not recorded" step_is_done bad
DRY_RUN=1
run_step dry count_step "dry" >/dev/null
expect 0 "dry run executes nothing" test "$COUNT" -eq 1
expect 1 "dry run records nothing" step_is_done dry

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
