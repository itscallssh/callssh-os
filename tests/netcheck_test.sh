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
    WORK=$work NETCHECK_CURL=$work/curl bash "$NC" "$work/list" >"$work/out" 2>&1
}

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

# shellcheck disable=SC2016  # pacman's $repo and $arch
printf 'CacheServer = https://x/$repo/os/$arch\n' >"$work/list"
run
check "a list without Server is a usage error" test $? -eq 2

echo "$PASS passed, $FAIL failed"
((FAIL == 0))
