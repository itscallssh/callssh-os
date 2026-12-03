#!/usr/bin/env bash
# tests/ci/iso-inputs.sh: the key changes with anything that goes into the
# ISO, with the main commit and with the compression, and not with tests/
# or .github/ (a run by hand reuses an earlier ISO only on the same key).
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
KEY=$ROOT/tests/ci/iso-inputs.sh
PASS=0 FAIL=0
check() { local n=$1; shift; if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL $n"; fi; }
w=$(mktemp -d)
trap 'rm -rf -- "$w"' EXIT
g() { git -C "$w" -c user.name=t -c user.email=t@invalid "$@" >/dev/null 2>&1; }
g init -q -b main
mkdir -p "$w/iso" "$w/tests/e2e" "$w/.github/workflows"
echo a >"$w/iso/build.sh"; echo t >"$w/tests/e2e/x.sh"; echo w >"$w/.github/workflows/x.yml"
g add -A && g commit -q -m one
key() { (cd "$w" && bash "$KEY" "$1" | sed 's/^key=//'); }
k1=$(key fast)
check "the key's form" grep -qE '^[0-9a-f]{16}-[0-9a-f]{12}-fast$' <<<"$k1"
g checkout -q -b topic
echo t2 >"$w/tests/e2e/x.sh"; echo w2 >"$w/.github/workflows/x.yml"; g commit -qam tests
check "tests/ and .github/ do not change it" test "$(key fast)" = "$k1"
check "the compression is in it" test "$(key release)" = "${k1%fast}release"
echo b >"$w/iso/build.sh"; g commit -qam iso
k2=$(key fast)
check "what goes into the ISO does" test "$k2" != "$k1"
echo b >"$w/README.md"; g add -A; g commit -qm readme
check "any other file does too" test "$(key fast)" != "$k2"
k3=$(key fast)
g checkout -q main; echo m >"$w/LICENSE"; g add -A; g commit -qm main; g checkout -q topic
merged() { g merge -q --no-edit main && test "$(key fast)" != "$k3"; }
check "merging a newer main changes it" merged
# Only main moves, the tree stays: an empty commit on main, merged.
g checkout -q main; g commit -q --allow-empty -m empty; g checkout -q topic
k4=$(key fast)
g merge -q --no-edit main
check "the main commit it is built on is in it" test "$(key fast)" != "$k4" -a "${k4%%-*}" = "$(key fast | cut -d- -f1)"
refused() { ! (cd "$w" && bash "$KEY" slow 2>/dev/null); }
check "fast or release only" refused
echo "$PASS passed, $FAIL failed"
((FAIL == 0))
