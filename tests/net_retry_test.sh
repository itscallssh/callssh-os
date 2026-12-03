#!/usr/bin/env bash
# tests/ci/net-retry.sh (ADR 0037): a command that failed on a known network
# flake runs again, a bounded number of times, each retry logged; any other
# failure, and any failure naming a bad signature, is not retried.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
NR=$ROOT/tests/ci/net-retry.sh
PASS=0 FAIL=0
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
ok() { # ok NAME CMD...
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}

# flaky N STATUS MESSAGE: fails with STATUS and MESSAGE N times, then succeeds.
cat >"$tmp/flaky" <<'EOF'
#!/usr/bin/env bash
n=$(cat "$CALLS" 2>/dev/null || echo 0)
echo $((n + 1)) >"$CALLS"
if ((n < $1)); then printf '%s\n' "$3"; exit "$2"; fi
echo done
EOF
chmod +x "$tmp/flaky"
run() { # run EXPECTED_STATUS EXPECTED_CALLS NAME [net-retry args] -- flaky args
    local want=$1 calls=$2 name=$3 got out
    shift 3
    rm -f "$tmp/calls"
    out=$(CALLS=$tmp/calls bash "$NR" --delay 0 "$@" 2>&1)
    got=$?
    ok "$name: exit $want" test "$got" = "$want"
    ok "$name: ran $calls times" test "$(cat "$tmp/calls" 2>/dev/null || echo 0)" = "$calls"
    printf '%s\n' "$out" >"$tmp/out"
}

M404="error: failed retrieving file 'openssl-3-3.5.9-2-x86_64.pkg.tar.zst.sig' from fastly.mirror.pkgbuild.com : The requested URL returned error: 404"
MTIME="error: failed retrieving file 'core.db' from archive.archlinux.org : Operation timed out after 10001 milliseconds with 0 out of 0 bytes received"
run 0 2 "a mirror's 404 for a .sig, once" -- "$tmp/flaky" 1 1 "$M404"
ok "the retry is a warning naming the line" grep -q '^::warning::net-retry: .*attempt 1 of 3.*returned error: 404' "$tmp/out"
run 0 3 "an archive timeout, twice" -- "$tmp/flaky" 2 1 "$MTIME"
run 1 3 "a flake every time stops after the attempts" -- "$tmp/flaky" 9 1 "$MTIME"
ok "and says so as an error" grep -q '^::error::net-retry: .* failed 3 times on network errors' "$tmp/out"
run 1 2 "--attempts 2" --attempts 2 -- "$tmp/flaky" 9 1 "$M404"
run 7 1 "a test failure is not retried" -- "$tmp/flaky" 9 7 "FAIL 3 tests"
ok "and says why" grep -q 'not on a known network flake: not retried' "$tmp/out"
run 1 1 "a plain 404 from curl is not a flake" -- "$tmp/flaky" 9 1 "curl: (22) The requested URL returned error: 404"
run 1 1 "a bad signature is never retried" -- "$tmp/flaky" 9 1 "$M404"$'\n'"error: simurvan: signature from \"x\" is invalid"
run 1 1 "a corrupted package is never retried" -- "$tmp/flaky" 9 1 "$MTIME"$'\n'"error: failed to commit transaction (invalid or corrupted package (PGP signature))"
run 0 1 "a success runs once" -- "$tmp/flaky" 0 1 x
for bad in "--attempts 0" "--attempts 6" "--delay 121" "--delay x"; do
    # shellcheck disable=SC2086  # two words on purpose
    ok "refuses $bad" test "$(bash "$NR" $bad -- true >/dev/null 2>&1; echo $?)" = 2
done
ok "refuses no command" test "$(bash "$NR" -- >/dev/null 2>&1; echo $?)" = 2

echo "net-retry: $PASS passed, $FAIL failed"
((FAIL == 0))
