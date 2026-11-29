#!/usr/bin/env bash
# The aarch64 base for one snapshot date (ADR 0016): the packages an
# installed system needs, resolved by pacman against Arch Linux Ports
# (drzee.net), each one checked against upstream's database and key, and
# signed again with ours into two repositories, simurvan-core and
# simurvan-extra.
#
#   packaging/aarch64-snapshot.sh resolve WORK   WORK/list.tsv: repo, name, version, file
#   packaging/aarch64-snapshot.sh fetch WORK     WORK/pool: the files, verified
#   KEY_FPR=... packaging/aarch64-snapshot.sh repos WORK
#                                                WORK/repo/<repo>: signed repositories
#   packaging/aarch64-snapshot.sh gate WORK      versions against the x86_64 snapshot
#   KEY_FPR=... packaging/aarch64-snapshot.sh all WORK
#   packaging/aarch64-snapshot.sh roots          the package names resolve starts from
#
# Settings: packaging/aarch64.conf, the date: packaging/snapshot.conf.
# For tests: AARCH64_CONF (another settings file), AARCH64_ROOTS (names to
# resolve instead of roots) and X86_DB_URL (the x86_64 databases' base,
# normally the archive's day). resolve needs
# pacman (Arch Linux) and root (pacman -Sy, into WORK only: the machine's
# own pacman database and configuration are not touched).

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd -- "$HERE/.." && pwd)
# shellcheck source=aarch64.conf
source "${AARCH64_CONF:-$HERE/aarch64.conf}"
# shellcheck source=snapshot.conf
source "$HERE/snapshot.conf"
die() { printf 'aarch64-snapshot: %s\n' "$*" >&2; exit 1; }
say() { printf '==> %s\n' "$*"; }

# desc_field DESC FIELD: the first value of %FIELD% in a pacman desc file.
desc_field() { awk -v f="%$2%" '$0 == f { getline; print; exit }' "$1"; }

# Read a PKGBUILD's variables, as makepkg would for aarch64 (in a
# subshell: it sets globals). A PKGBUILD is not written for set -eu.
pkgbuild_vars() {
    set +eu
    # shellcheck disable=SC2034  # read by the PKGBUILD
    CARCH=aarch64
    depends=() depends_aarch64=()
    # shellcheck disable=SC1090
    source "$1" >/dev/null 2>&1 || die "cannot read $1"
    set -eu
}

# Package names our own repository builds ([simurvan]); never copied.
own_names() {
    local b
    for b in "$HERE"/*/PKGBUILD; do
        (
            pkgbuild_vars "$b"
            # shellcheck disable=SC2154
            printf '%s\n' "${pkgname[@]}"
        )
    done | sort -u
}

# The packages to resolve: AARCH64_BASE, the installer's list, the extra
# list, and the dependencies of our own packages (not the packages, which
# [simurvan] serves). Version constraints are dropped: the version is the
# snapshot's, and the gate compares what matters.
roots() {
    local own b
    own=$(own_names)
    {
        # shellcheck disable=SC2086  # a word list
        printf '%s\n' $AARCH64_BASE
        sed -e 's/#.*//' "$ROOT"/installer/packages/*.txt "$HERE/aarch64-extra.txt"
        for b in "$HERE"/*/PKGBUILD; do
            (
                pkgbuild_vars "$b"
                # shellcheck disable=SC2154
                printf '%s\n' "${depends[@]}" "${depends_aarch64[@]}"
            )
        done
    } | sed -E 's/[<>=].*//; s/[[:space:]]+//g' | grep -v '^$' | sort -u | grep -vxF -f <(printf '%s\n' "$own")
}

pacman_conf() { # pacman_conf WORK
    local r
    {
        printf '[options]\nArchitecture = aarch64\n'
        # Upstream databases are unsigned: each package is checked in
        # fetch, against the SHA-256 here and the upstream key.
        printf 'SigLevel = Never\n'
        for r in $AARCH64_REPOS; do
            # shellcheck disable=SC2016  # pacman's variable
            printf '[%s]\nServer = %s/$repo/os/$arch\n' "$r" "$AARCH64_UPSTREAM"
        done
    } >"$1/pacman.conf"
}

resolve() {
    local w=$1
    command -v pacman >/dev/null || die "resolve needs pacman"
    mkdir -p -- "$w/db" "$w/cache"
    pacman_conf "$w"
    local p=(pacman --config "$w/pacman.conf" --dbpath "$w/db" --cachedir "$w/cache" --noconfirm --disable-sandbox)
    "${p[@]}" -Syy >/dev/null || die "cannot read the upstream databases"
    if [[ -n ${AARCH64_ROOTS:-} ]]; then
        read -ra want <<<"$AARCH64_ROOTS"
    else
        mapfile -t want < <(roots)
    fi
    ((${#want[@]})) || die "nothing to resolve"
    # pacman's own resolver, from an empty system: every package the
    # targets pull in, with the provider pacman would pick on install.
    "${p[@]}" -Sp --print-format '%r	%n	%v	%l' "${want[@]}" >"$w/resolved" ||
        die "pacman cannot resolve the set (a package is missing upstream?)"
    awk -F'\t' 'BEGIN { OFS = "\t" } { n = split($4, u, "/"); print $1, $2, $3, u[n] }' "$w/resolved" |
        sort -t$'\t' -k1,1 -k2,2 >"$w/list.tsv"
    local r
    while read -r r; do
        [[ " $AARCH64_REPOS " == *" $r "* ]] || die "resolved into an unknown repository: $r"
    done < <(cut -f1 "$w/list.tsv" | sort -u)
    say "resolved $(wc -l <"$w/list.tsv") packages ($(cut -f1 "$w/list.tsv" | sort | uniq -c | awk '{ printf "%s %s ", $2, $1 }'))"
}

# The desc file of a package in a synced upstream database.
desc_of() { # desc_of WORK REPO NAME VERSION
    local d=$1/descs/$2
    if [[ ! -d $d ]]; then
        mkdir -p -- "$d"
        tar -xf "$1/db/sync/$2.db" -C "$d" || die "cannot read the $2 database"
    fi
    printf '%s/%s-%s/desc' "$d" "$3" "$4"
}

fetch() {
    local w=$1 repo name ver file desc sum gh
    [[ -s $w/list.tsv ]] || die "run resolve first"
    mkdir -p -- "$w/pool"
    gh=$(mktemp -d)
    trap 'rm -rf -- "$gh"' RETURN
    GNUPGHOME=$gh gpg --batch --quiet --import "$AARCH64_UPSTREAM_KEYFILE" 2>/dev/null || die "cannot import the upstream key"
    # Downloads in parallel; verification below, one by one.
    awk -F'\t' -v u="$AARCH64_UPSTREAM" '{ print u "/" $1 "/os/aarch64/" $4 }' "$w/list.tsv" |
        sed 'p; s/$/.sig/' |
        (cd "$w/pool" && xargs -r -n1 -P8 curl -fsSLO --retry 5 --retry-all-errors) ||
        die "a download failed"
    while IFS=$'\t' read -r repo name ver file; do
        desc=$(desc_of "$w" "$repo" "$name" "$ver")
        [[ -f $desc ]] || die "$name $ver is not in the $repo database"
        [[ $(desc_field "$desc" FILENAME) == "$file" ]] || die "$file: not the file the database names"
        sum=$(desc_field "$desc" SHA256SUM)
        [[ $sum =~ ^[0-9a-f]{64}$ ]] || die "$file: no SHA-256 in the database"
        [[ $(sha256sum <"$w/pool/$file" | cut -d' ' -f1) == "$sum" ]] || die "$file: SHA-256 does not match the database"
        # The signature must be good and made by the pinned key (a subkey
        # of it counts; VALIDSIG's last field is the primary fingerprint).
        GNUPGHOME=$gh gpg --batch --status-fd 1 --verify "$w/pool/$file.sig" "$w/pool/$file" 2>/dev/null |
            awk -v k="$AARCH64_UPSTREAM_KEY" '$2 == "VALIDSIG" && $NF == k { ok = 1 } END { exit !ok }' ||
            die "$file: no valid signature by $AARCH64_UPSTREAM_KEY"
    done <"$w/list.tsv"
    say "verified $(wc -l <"$w/list.tsv") packages: SHA-256 and upstream signature"
}

# A file name in the set GitHub keeps as uploaded: [A-Za-z0-9._-].
safe_name() { LC_ALL=C tr -c 'A-Za-z0-9._-' '_' <<<"$1" | head -c "${#1}"; }

repos() {
    local w=$1 r files n
    [[ -n ${KEY_FPR:-} ]] || die "KEY_FPR is not set"
    [[ -s $w/list.tsv ]] || die "run resolve and fetch first"
    for r in $AARCH64_REPOS; do
        mapfile -t files < <(awk -F'\t' -v r="$r" '$1 == r { print $4 }' "$w/list.tsv")
        n=${#files[@]}
        ((n)) || continue
        ((2 * n + 4 <= AARCH64_ASSET_LIMIT)) ||
            die "simurvan-$r would have $((2 * n + 4)) assets, over $AARCH64_ASSET_LIMIT (ADR 0016: a new ADR, never fewer packages)"
        # GitHub renames release assets with characters outside
        # [A-Za-z0-9._-] (an epoch's ":", a "+"), and pacman asks for the
        # name the database gives. So the copy names each file in that set;
        # pacman reads the package's name and version from inside it.
        rm -rf -- "$w/repo/$r" "$w/stage/$r"
        mkdir -p -- "$w/stage/$r"
        local f safe staged=()
        for f in "${files[@]}"; do
            safe=$(safe_name "$f")
            [[ ! -e $w/stage/$r/$safe ]] || die "two files would both be named $safe"
            ln -- "$w/pool/$f" "$w/stage/$r/$safe" 2>/dev/null || cp -- "$w/pool/$f" "$w/stage/$r/$safe"
            staged+=("$safe")
        done
        (cd "$w/stage/$r" && DB_NAME=simurvan-$r bash "$HERE/make-repo.sh" "$w/repo/$r" "${staged[@]}") >/dev/null
        say "simurvan-$r: $n packages, $((2 * n + 4)) assets, signed by $KEY_FPR"
    done
}

gate() {
    local w=$1 r base n av xv bad=0
    local x=$w/x86
    [[ -d $w/db/sync ]] || die "run resolve first"
    base=${X86_DB_URL:-$ARCHIVE_URL/$SNAPSHOT}
    mkdir -p -- "$x"
    for r in $AARCH64_REPOS; do
        curl -fsSL --retry 5 -o "$x/$r.db" "$base/$r/os/x86_64/$r.db" || die "cannot download the x86_64 $r database"
    done
    # name<TAB>version for both architectures, first repository wins.
    vers() { # vers DIR
        for r in $AARCH64_REPOS; do
            tar -xOf "$1/$r.db" --wildcards '*/desc' | awk '
                /^%NAME%$/ { getline; n = $0 } /^%VERSION%$/ { getline; print n "\t" $0 }'
        done | awk -F'\t' '!seen[$1]++' | sort
    }
    vers "$w/db/sync" >"$w/aarch64.versions"
    vers "$x" >"$x/versions"
    for n in $AARCH64_GATE; do
        av=$(awk -F'\t' -v n="$n" '$1 == n { print $2 }' "$w/aarch64.versions")
        xv=$(awk -F'\t' -v n="$n" '$1 == n { print $2 }' "$x/versions")
        if [[ -n $av && $av == "$xv" ]]; then
            say "gate $n $av"
        else
            printf 'GATE %s: aarch64 %s, x86_64 %s\n' "$n" "${av:-missing}" "${xv:-missing}" >&2
            bad=1
        fi
    done
    # Every other difference in the copied set, listed for the pull request.
    while IFS=$'\t' read -r _ n av _; do
        xv=$(awk -F'\t' -v n="$n" '$1 == n { print $2 }' "$x/versions")
        [[ $av == "$xv" ]] && continue
        printf 'differs %s: aarch64 %s, x86_64 %s\n' "$n" "$av" "${xv:-none}"
    done <"$w/list.tsv" | tee "$w/differences"
    say "$(wc -l <"$w/differences") copied packages differ from x86_64 $SNAPSHOT"
    ((bad == 0)) || die "version gate failed"
}

cmd=${1:-}
if [[ $cmd == roots ]]; then
    roots
    exit
fi
w=${2:-}
[[ -n $w ]] || die "usage: $0 resolve|fetch|repos|gate|all WORK"
mkdir -p -- "$w"
w=$(cd -- "$w" && pwd)
case $cmd in
resolve | fetch | repos | gate) "$cmd" "$w" ;;
all) resolve "$w" && gate "$w" && fetch "$w" && repos "$w" ;;
*) die "unknown command: $cmd" ;;
esac
