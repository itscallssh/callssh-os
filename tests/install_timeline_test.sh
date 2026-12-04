#!/usr/bin/env bash
# tests/e2e/install_timeline.py (ADR 0039): each step's seconds from the
# installer's events (the last run), and the commands and stretches of
# files inside them from the E2E-TL lines, as TSV.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
F=$ROOT/tests/fixtures/timeline
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
ok() { # ok NAME COMMAND...
    local name=$1; shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
out=$(python3 "$ROOT/tests/e2e/install_timeline.py" "$F/events.jsonl" "$F/serial.log" "$T")
ok "exits 0" test $? -eq 0
ok "the last run's steps" diff <(printf '1\tA\t1.5\n2\tB\t42.6\n') "$T/install-steps.tsv"
ok "the archive's files: 10 s in step 7" grep -qxF $'2\t10\t7\t(files: archive)' "$T/install-timeline.tsv"
ok "the live system's files: 28 s" grep -qxF $'12\t28\t7\t(files: live)' "$T/install-timeline.tsv"
ok "a command until the next line" grep -qxF $'40\t4\t7\t$ arch-chroot /mnt pacman-key --init' "$T/install-timeline.tsv"
ok "no step markers in the timeline" bash -c "! grep -q '==>' '$T/install-timeline.tsv'"
ok "printed" grep -qF "sum 44.1" <<<"$out"
rm -f "$T"/*.tsv
python3 "$ROOT/tests/e2e/install_timeline.py" /nonexistent /nonexistent "$T" >/dev/null
ok "nothing to read: exit 0, no files" test $? -eq 0 -a ! -e "$T/install-steps.tsv"
echo "install-timeline: $PASS passed, $FAIL failed"
((FAIL == 0))
