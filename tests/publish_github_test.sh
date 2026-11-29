#!/usr/bin/env bash
# packaging/publish-github.sh against a local stand-in for GitHub's release
# API (tests/fixtures/github_releases_mock.py): a channel release it creates
# is never marked "latest" (GitHub would make every new channel the latest
# release of simurlabs/pkgs), and a release that already exists keeps the
# flag it has. Uses the candidates channel, whose path needs only gpg: the
# release is created the same way for every channel. Needs python3, curl,
# jq, gpg; no root, nothing outside a temporary directory.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 8 <<<"$out")"
    fi
}

work=$(mktemp -d)
srv=''
trap '[[ -n $srv ]] && kill "$srv" 2>/dev/null; rm -rf -- "$work"' EXIT
port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
mkdir -p "$work/gh"
python3 "$ROOT/tests/fixtures/github_releases_mock.py" "$port" "$work/gh" &
srv=$!
for _ in $(seq 50); do curl -fs -o /dev/null -H 'Authorization: Bearer test-token' "http://127.0.0.1:$port/repos/o/r/releases" && break; sleep 0.1; done

export GNUPGHOME=$work/gnupg
mkdir -m700 "$GNUPGHOME"
gpg --batch --quiet --quick-gen-key --passphrase '' 'throwaway <test@simurvan.invalid>' ed25519 sign never 2>/dev/null
mkdir -p "$work/pkgs"
p=$work/pkgs/tool-1.0-1-x86_64.pkg.tar.zst
head -c 2000 /dev/urandom >"$p"
gpg --batch --quiet --detach-sign -o "$p.sig" "$p"

export GH_TOKEN=test-token PUBLISH_API=http://127.0.0.1:$port PUBLISH_UPLOADS=http://127.0.0.1:$port
export PUBLISH_REPO_URL=http://127.0.0.1:$port/no-such-download
publish() { bash "$ROOT/packaging/publish-github.sh" "$@"; }

# The stand-in follows GitHub: a release created without make_latest is
# the latest one. publish-github.sh must say "false".
check "publish to a new channel release" publish candidates "$p"
check "one release, candidates" bash -c "[[ \$(jq '.releases | length' '$work/gh/state.json') == 1 && \$(jq -r '.releases[0].tag_name' '$work/gh/state.json') == candidates ]]"
check "created as not the latest" bash -c "[[ \$(jq -r '.releases[0].make_latest' '$work/gh/state.json') == false ]]"
check "the package and its signature are there" bash -c "[[ \$(jq -r '[.releases[0].assets[].name] | sort | join(\" \")' '$work/gh/state.json') == 'tool-1.0-1-x86_64.pkg.tar.zst tool-1.0-1-x86_64.pkg.tar.zst.sig' ]]"

# A release that exists keeps its flag, whatever it is: publishing never
# moves "latest" (an operator may have set it on purpose).
python3 - "$work/gh/state.json" <<'EOF'
import json, sys
s = json.load(open(sys.argv[1]))
s["releases"][0]["make_latest"] = "true"
json.dump(s, open(sys.argv[1], "w"))
EOF
q=$work/pkgs/tool-1.1-1-x86_64.pkg.tar.zst
head -c 2000 /dev/urandom >"$q"
gpg --batch --quiet --detach-sign -o "$q.sig" "$q"
check "publish to the existing release" publish candidates "$q"
check "still one release" bash -c "[[ \$(jq '.releases | length' '$work/gh/state.json') == 1 ]]"
check "its flag is unchanged" bash -c "[[ \$(jq -r '.releases[0].make_latest' '$work/gh/state.json') == true ]]"
check "the new package was added" bash -c "[[ \$(jq '.releases[0].assets | length' '$work/gh/state.json') == 4 ]]"

printf 'publish-github: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
