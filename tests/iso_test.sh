#!/usr/bin/env bash
# Tests for the ISO scripts that run anywhere (no Arch, no root needed).
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
INSTALL="$ROOT/iso/profile/airootfs/usr/local/bin/callssh-install"
GEN="$ROOT/iso/profile/airootfs/usr/local/lib/callssh/archinstall-config"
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
gen() { CALLSSH_SYS_BLOCK="$tmp/sys" USERNAME=saman PASSWORD_HASH='$6$s$h' \
    python3 "$GEN" "/dev/$1" callssh Asia/Tehran "$ROOT/installer/packages/base.txt" "$tmp/out-$1"; }

expect 0 "config for a 40 GiB disk" gen vda
expect 1 "refuses a disk under 20 GiB" gen vdb
expect 2 "needs credentials in the environment" \
    env CALLSSH_SYS_BLOCK="$tmp/sys" python3 "$GEN" /dev/vda h UTC "$ROOT/installer/packages/base.txt" "$tmp/x"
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

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
