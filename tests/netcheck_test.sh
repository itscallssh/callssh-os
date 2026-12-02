#!/usr/bin/env bash
# The installer's network check (iso/.../lib/simurvan/netcheck) with a
# stand-in curl: it asks the real download hosts, passes while one archive
# Server answers, and names each failing host with a reason.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
NC=$ROOT/iso/profile/airootfs/usr/local/lib/simurvan/netcheck
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
# curl stand-in: the behaviour of each host comes from $work/hosts
# ("host exit http_code"); every URL asked is logged.
cat >"$work/curl" <<'S'
#!/usr/bin/env bash
url=${!#}
echo "$url" >>"$WORK/asked"
host=${url#https://}; host=${host%%/*}
read -r _ rc code < <(grep "^$host " "$WORK/hosts" || echo "x 6 000")
printf '%s' "$code"
exit "$rc"
S
chmod +x "$work/curl"
cat >"$work/list" <<'L'
# Written by the simurvan-snapshot package
CacheServer = https://fastly.mirror.pkgbuild.com/$repo/os/$arch
Server = https://archive.archlinux.org/repos/2026/11/28/$repo/os/$arch
Server = https://umea.archive.pkgbuild.com/repos/2026/11/28/$repo/os/$arch
L
run() { # run HOSTS...: netcheck with these host lines; output in $work/out
    printf '%s\n' "$@" >"$work/hosts"
    rm -f -- "$work/asked"
    WORK=$work NETCHECK_CURL=$work/curl NETCHECK_SYSNET=$work/net bash "$NC" "$work/list" >"$work/out" 2>&1
}
net() { # net DEV:STATE[:wifi]...: the machine's network devices
    rm -rf -- "$work/net"
    mkdir -p "$work/net/lo"
    echo unknown >"$work/net/lo/operstate"
    local spec dev state kind
    for spec in "$@"; do
        IFS=: read -r dev state kind <<<"$spec"
        mkdir -p "$work/net/$dev"
        echo "$state" >"$work/net/$dev/operstate"
        [[ $kind == wifi ]] && mkdir -p "$work/net/$dev/wireless"
    done
}
net enp1s0:up

run "fastly.mirror.pkgbuild.com 0 200" "archive.archlinux.org 0 200" "umea.archive.pkgbuild.com 0 200"
check "all answer: passes" test $? -eq 0
check "it asks each host for the snapshot's core.db" grep -qx 'https://archive.archlinux.org/repos/2026/11/28/core/os/x86_64/core.db' "$work/asked"
check "and the cache's" grep -qx 'https://fastly.mirror.pkgbuild.com/core/os/x86_64/core.db' "$work/asked"

run "fastly.mirror.pkgbuild.com 6 000" "archive.archlinux.org 0 200" "umea.archive.pkgbuild.com 28 000"
check "one archive server is enough" test $? -eq 0
check "a failed cache is named, with DNS as the reason" grep -q 'FAIL CacheServer  fastly.mirror.pkgbuild.com: name not resolved (DNS)' "$work/out"
check "a timeout is named" grep -q 'FAIL Server       umea.archive.pkgbuild.com: timed out' "$work/out"

run "fastly.mirror.pkgbuild.com 0 200" "archive.archlinux.org 60 000" "umea.archive.pkgbuild.com 0 404"
check "no archive server: fails" test $? -eq 1
check "TLS points at the clock" grep -q 'archive.archlinux.org: TLS failed (is the clock right?' "$work/out"
check "an HTTP error is named" grep -q 'umea.archive.pkgbuild.com: HTTP 404' "$work/out"
check "a failing host is tried twice" test "$(grep -c 'archive.archlinux.org' "$work/asked")" -eq 2

# What to do, from what it saw. Only the advice that fits is printed.
down=("fastly.mirror.pkgbuild.com 6 000" "archive.archlinux.org 6 000" "umea.archive.pkgbuild.com 6 000")
net enp7s0:down wlan0:down:wifi
run "${down[@]}"
check "nothing connected: fails" test $? -eq 1
check "the devices are listed, Wi-Fi marked" grep -q 'Network devices: enp7s0 down, wlan0 (Wi-Fi) down' "$work/out"
check "nothing connected: cable or the iwctl line for this Wi-Fi device" grep -q 'iwctl station wlan0 connect "NETWORK NAME"' "$work/out"
check "nothing connected: no DNS, firewall or clock advice" bash -c "! grep -qE 'DNS does|firewall|clock is wrong|block' '$work/out'"
net enp7s0:down
run "${down[@]}"
check "no Wi-Fi device: no Wi-Fi advice" bash -c "grep -q 'Plug in a cable.' '$work/out' && ! grep -q iwctl '$work/out'"
net
run "${down[@]}"
check "no device at all: says the card has no driver" grep -q 'No network device was found' "$work/out"
net enp7s0:up wlan0:down:wifi
run "${down[@]}"
check "connected, every name fails: DNS, and only DNS" bash -c "grep -q 'no host name resolves' '$work/out' && ! grep -qE 'iwctl|firewall|clock is wrong|mirrors answer' '$work/out'"
run "fastly.mirror.pkgbuild.com 0 200" "archive.archlinux.org 7 000" "umea.archive.pkgbuild.com 7 000"
check "mirror answers, archive does not: blocked" bash -c "grep -q 'mirrors answer but the archive does not' '$work/out' && ! grep -qE 'firewall or proxy|resolves' '$work/out'"
run "fastly.mirror.pkgbuild.com 28 000" "archive.archlinux.org 60 000" "umea.archive.pkgbuild.com 60 000"
check "TLS: the clock and how to set it" grep -q 'timedatectl set-time' "$work/out"
run "fastly.mirror.pkgbuild.com 0 200" "archive.archlinux.org 0 200" "umea.archive.pkgbuild.com 0 200"
check "a pass prints no advice" bash -c "! grep -q 'Network devices' '$work/out'"

# shellcheck disable=SC2016  # pacman's $repo and $arch
printf 'CacheServer = https://x/$repo/os/$arch\n' >"$work/list"
run
check "a list without Server is a usage error" test $? -eq 2

echo "$PASS passed, $FAIL failed"
((FAIL == 0))
