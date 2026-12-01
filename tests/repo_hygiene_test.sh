#!/bin/bash
# repo_hygiene_test.sh: no build leftovers in git (ADR 0027 decision 1).
# Refuses tracked Python wheels and bytecode, and any tracked file over
# 1 MiB outside docs/assets/ (pictures for the docs). A big file that must
# be in git is added to ALLOWED below with a reason.
set -euo pipefail
cd "$(dirname "$0")/.."
LIMIT=$((1024 * 1024))
ALLOWED=()   # path patterns, e.g. 'docs/assets/*'
fail=0
while IFS= read -r -d '' f; do
    case "$f" in
    *.whl | *.pyc | */__pycache__/* | __pycache__/*)
        echo "FAIL: build leftover tracked: $f"
        fail=1
        continue
        ;;
    docs/assets/*) continue ;;
    esac
    for a in "${ALLOWED[@]}"; do
        # shellcheck disable=SC2053
        [[ $f == $a ]] && continue 2
    done
    [ -f "$f" ] || continue
    size=$(stat -c %s -- "$f")
    if [ "$size" -gt "$LIMIT" ]; then
        echo "FAIL: $f is $size bytes (over 1 MiB, outside docs/assets/)"
        fail=1
    fi
done < <(git ls-files -z)
[ "$fail" = 0 ] && echo "PASS: repository hygiene"
exit "$fail"
