#!/usr/bin/env bash
# tests/ci/speed-summary.py (ADR 0037): the speed tables of a run, from
# fixtures of GitHub's API answers and the install job's VM seconds.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
F=$ROOT/tests/fixtures/speed
PASS=0 FAIL=0
has() { # has NAME LINE: the summary holds LINE exactly
    if grep -qxF -- "$2" <<<"$out"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s: no line %s\n' "$1" "$2"; fi
}
out=$(python3 "$ROOT/tests/ci/speed-summary.py" --jobs "$F/jobs.json" --runs "$F/runs.json" --run-id 2 \
    --timings "$F/timings.tsv" --iso-bytes 2362232012 --compression fast --installed-seconds 121 --login-shell-ms 2840 \
    --now 2026-12-03T09:31:00Z) || { echo "FAIL speed-summary.py exited $?"; exit 1; }
has "build job" "| Build the ISO | 8:00 | +0:00 | success |"
has "install job" "| Install from the ISO and test the installed system (x86_64 UEFI VM) | 15:00 | +8:10 | success |"
has "a failed job" "| Live ISO checks | 11:00 | +8:11 | failure |"
has "a running job" "| Speed summary | 0:20 | +23:20 | running |"
has "a skipped job" "| Skipped one |  |  | skipped |"
has "run wall" "This run so far: **23:10** from its first job's start."
has "ISO size" "ISO under test: **2253 MiB** (2362232012 bytes), fast compression (ADR 0037)."
has "install VM" "| install | 430 | ended |"
has "a timeout" "| kernel-boot9 | 60 | timeout |"
has "chains" "Canary chain 265 s, kernel chain 150 s, side by side."
has "installer seconds" "The installer itself: 121 s (its own count, after the cut-off install)."
has "login to shell" "Login to the shell's layers on boot 1: 2840 ms (logind's session of the user to the island and the rail in hyprctl layers)."
has "other workflow" "| CI | 11:00 | success |"
has "this run" "| ISO E2E | 23:50 | running (this summary) |"
has "a running workflow" "| Limine | 23:55 | running |"
has "whole PR" "Whole pull request: **24:00** so far (still running)."
out=$(python3 "$ROOT/tests/ci/speed-summary.py" --jobs "$F/jobs.json" --runs "$F/runs.json" --timings /nonexistent \
    --now 2026-12-03T09:31:00Z) || { echo "FAIL speed-summary.py without timings exited $?"; exit 1; }
has "no timings" "The install job left no timings."
grep -q "Login to the shell" <<<"$out" && { FAIL=$((FAIL + 1)); echo "FAIL a login time without a measure"; } || PASS=$((PASS + 1))
echo "speed-summary: $PASS passed, $FAIL failed"
((FAIL == 0))
