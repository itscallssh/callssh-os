#!/usr/bin/env bash
# Import the repository signing key from $KEY (the PKG_SIGNING_KEY secret)
# into gpg, and check it is the key packaging/repo.conf names. Used by the
# Packages and Promote workflows.
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
[[ -n ${KEY:-} ]] || { echo "::error::the PKG_SIGNING_KEY secret is missing"; exit 1; }
# Copied on a phone, the armor lines (BEGIN/END) are easily left out: put
# them back around the body. The fingerprint check below still decides
# whether this is the right key.
k=$(printf '%s\n' "$KEY" | tr -d '\r')
case $k in
    *"BEGIN PGP PRIVATE KEY BLOCK"*) ;;
    *) k=$(printf -- '-----BEGIN PGP PRIVATE KEY BLOCK-----\n\n%s\n-----END PGP PRIVATE KEY BLOCK-----\n' "$k") ;;
esac
printf '%s\n' "$k" | gpg --batch --import ||
    { echo "::error::PKG_SIGNING_KEY is not an OpenPGP private key: paste the whole output of gpg --armor --export-secret-keys"; exit 1; }
gpg --batch --list-secret-keys "$REPO_KEY_FPR" >/dev/null ||
    { echo "::error::PKG_SIGNING_KEY is not the key $REPO_KEY_FPR named in packaging/repo.conf"; exit 1; }
