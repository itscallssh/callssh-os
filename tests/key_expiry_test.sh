#!/usr/bin/env bash
# The repository key must stay valid: after it expires pacman refuses the
# simurvan repository and no system can update. Fails when the key in
# packaging/simurvan-keyring/simurvan.asc is not the one repo.conf names, or
# expires within MIN_DAYS (default 90): time to extend it
# (docs/KEY-ROTATION.md). Needs gpg only.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=../packaging/repo.conf
source "$ROOT/packaging/repo.conf"
MIN_DAYS=${MIN_DAYS:-90}
rec=$(gpg --batch --with-colons --show-keys "$ROOT/packaging/simurvan-keyring/simurvan.asc" 2>/dev/null)
fpr=$(awk -F: '$1 == "fpr" { print $10; exit }' <<<"$rec")
exp=$(awk -F: '$1 == "pub" { print $7; exit }' <<<"$rec")
if [[ $fpr != "$REPO_KEY_FPR" ]]; then
    echo "FAIL simurvan.asc holds $fpr, repo.conf names $REPO_KEY_FPR"
    exit 1
fi
if [[ -z $exp ]]; then
    echo "ok: the repository key never expires"
    exit 0
fi
now=$(date +%s)
days=$(((exp - now) / 86400))
when=$(date -u -d "@$exp" +%Y-%m-%d)
if ((days < MIN_DAYS)); then
    echo "FAIL the repository key expires on $when ($days days): extend it now (docs/KEY-ROTATION.md)"
    exit 1
fi
echo "ok: the repository key expires on $when ($days days left)"
