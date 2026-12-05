#!/usr/bin/env bash
# The ISO E2E install job's two speed aids, before a VM:
#  - Arch's linux packages kept in actions/cache (iso-e2e.yml), keyed by
#    packaging/snapshot.conf and tests/e2e/fetch-kernels.sh, and never a
#    check skipped: fetch-kernels.sh against a stand-in archive (a curl on
#    PATH serving a made-up snapshot) on a miss, a hit, a damaged cache, a
#    cache whose release does not match the snapshot's database, and an
#    archive whose release does not match it;
#  - the runner's CPU (tests/ci/host-cpu.sh): its row in timings.tsv, from
#    the workflow and iso-x86_64.sh. tests/speed_summary_test.sh reads it.
# Needs bash, coreutils, tar with gzip, python3 with yaml; no network.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
WF=$ROOT/.github/workflows/iso-e2e.yml
PASS=0 FAIL=0
ok() { # ok NAME COMMAND...: COMMAND succeeds
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
no() { # no NAME COMMAND...: COMMAND fails
    local name=$1
    shift
    if "$@"; then FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; else PASS=$((PASS + 1)); fi
}

w=$(mktemp -d)
trap 'rm -rf -- "$w"' EXIT

# ---- The workflow: the cache's steps, key and order --------------------
wf_check() {
    python3 - "$WF" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
steps = wf["jobs"]["install"]["steps"]
names = [s.get("name", "") for s in steps]
errors = []
def idx(pred, what):
    for i, s in enumerate(steps):
        if pred(s):
            return i
    errors.append(f"no step: {what}")
    return -1
restore = idx(lambda s: s.get("id") == "kernelcache", "id kernelcache")
fetch = idx(lambda s: "tests/e2e/fetch-kernels.sh" in s.get("run", ""), "fetch-kernels.sh")
save = idx(lambda s: str(s.get("uses", "")).startswith("actions/cache/save@")
           and "kernelcache" in s.get("with", {}).get("key", ""), "the kernel cache's save")
test = idx(lambda s: "tests/e2e/iso-x86_64.sh" in s.get("run", ""), "iso-x86_64.sh")
cpu = idx(lambda s: "tests/ci/host-cpu.sh" in s.get("run", ""), "host-cpu.sh")
if not errors:
    r, f, v = steps[restore], steps[fetch], steps[save]
    path = r.get("with", {}).get("path", "")
    want_key = "iso-kernels-v1-${{ hashFiles('packaging/snapshot.conf', 'tests/e2e/fetch-kernels.sh') }}"
    checks = [
        (str(r.get("uses", "")).startswith("actions/cache/restore@"), "restore uses actions/cache/restore"),
        (r.get("with", {}).get("key") == want_key, f"restore key is {want_key!r}, not {r.get('with', {}).get('key')!r}"),
        ("restore-keys" not in r.get("with", {}), "no restore-keys: another snapshot's kernels never come back"),
        (bool(path), "the cache has a path"),
        (f.get("run", "").split() == ["tests/e2e/fetch-kernels.sh", "/tmp/pool", path],
         f"fetch-kernels.sh gets the cache's path {path!r} as CACHE_DIR: {f.get('run')!r}"),
        ("if" not in f, "fetch-kernels.sh (and its checks) runs on a hit and a miss: no if"),
        (v.get("with", {}).get("path") == path, "save keeps the same path"),
        (v.get("with", {}).get("key") == "${{ steps.kernelcache.outputs.cache-primary-key }}", "save uses the restore's primary key"),
        (v.get("if") == "steps.kernelcache.outputs.cache-hit != 'true'", f"save only on a miss: {v.get('if')!r}"),
        ("always()" not in str(v.get("if", "")) and "failure()" not in str(v.get("if", "")),
         "save never after a failed fetch"),
        (restore < fetch < save < test, "restore, fetch, save, then the test"),
        (cpu < test, "the runner's CPU is logged before the test"),
    ]
    errors += [msg for good, msg in checks if not good]
for e in errors:
    print("  " + e)
sys.exit(1 if errors else 0)
PY
}
ok "iso-e2e.yml: the kernel cache and the CPU step" wf_check
grep_hashfiles_inputs() { # every file fetch-kernels.sh reads is in the key
    local f n=0
    while IFS= read -r f; do
        n=$((n + 1))
        grep -qF "'$f'" "$WF" || { echo "  fetch-kernels.sh reads $f, not in the cache key"; return 1; }
    done < <(grep -oE "[$]HERE/[.][.]/[.][.]/[A-Za-z0-9_./-]+" "$ROOT/tests/e2e/fetch-kernels.sh" | sed "s|^[$]HERE/[.][.]/[.][.]/||" | sort -u)
    ((n > 0))
}
ok "every repository file fetch-kernels.sh reads is in the key" grep_hashfiles_inputs

# ---- fetch-kernels.sh against a stand-in archive ----------------------
# shellcheck source=../packaging/snapshot.conf
source "$ROOT/packaging/snapshot.conf"
SRV=$w/srv
REPO=$SRV/repos/$SNAPSHOT/core/os/x86_64
mkdir -p "$REPO" "$SRV/packages/l/linux" "$w/bin"
NEW=linux-7.3.6.arch1-1-x86_64.pkg.tar.zst OLD=linux-7.3.5.arch1-2-x86_64.pkg.tar.zst
printf 'the new kernel\n' >"$REPO/$NEW"
printf 'its signature\n' >"$REPO/$NEW.sig"
printf 'the old kernel\n' >"$SRV/packages/l/linux/$OLD"
printf 'its signature\n' >"$SRV/packages/l/linux/$OLD.sig"
mkdir -p "$w/db/linux-7.3.6.arch1-1"
printf '%%FILENAME%%\n%s\n\n%%NAME%%\nlinux\n\n%%VERSION%%\n7.3.6.arch1-1\n\n%%SHA256SUM%%\n%s\n' \
    "$NEW" "$(sha256sum "$REPO/$NEW" | cut -d' ' -f1)" >"$w/db/linux-7.3.6.arch1-1/desc"
tar -C "$w/db" -czf "$REPO/core.db" linux-7.3.6.arch1-1
{
    for v in 7.3.4.arch1-1 7.3.5.arch1-1 7.3.5.arch1-2 7.3.6.arch1-1 7.3.6.arch1-2; do
        printf '<a href="linux-%s-x86_64.pkg.tar.zst">linux-%s-x86_64.pkg.tar.zst</a>\n' "$v" "$v"
    done
} >"$SRV/packages/l/linux/index.html"
# curl on PATH: the URL's path under $SRV, each one logged.
cat >"$w/bin/curl" <<'CURL'
#!/usr/bin/env bash
out='' url=''
while (($#)); do
    case $1 in
        -o) out=$2; shift 2 ;;
        -*) [[ $1 =~ ^--(retry|retry-delay|connect-timeout|speed-time|speed-limit)$ ]] && shift; shift ;;
        *) url=$1; shift ;;
    esac
done
path=${url#*://*/}
[[ $path == */ ]] && path+=index.html
echo "$path" >>"$CURL_LOG"
[[ -f $SRV/$path ]] || exit 22
cp -- "$SRV/$path" "$out"
CURL
chmod +x "$w/bin/curl"
export SRV CURL_LOG=$w/curl.log
CACHE=$w/cache
fk() { # fk OUT [CACHE]: fetch-kernels.sh with the stand-in, its output in $w/out.txt
    : >"$CURL_LOG"
    PATH=$w/bin:$PATH bash "$ROOT/tests/e2e/fetch-kernels.sh" "$@" >"$w/out.txt" 2>&1
}
asked() { grep -qxF -- "$1" "$CURL_LOG"; }
said() { grep -qF -- "$1" "$w/out.txt"; }
same() { [[ $(sha256sum <"$1") == $(sha256sum <"$2") ]]; }
kernels_ok() { # kernels_ok OUT: kernels.env and the four files, as the archive has them
    grep -qxF "NEW_PKG=$NEW" "$1/kernels.env" && grep -qxF "OLD_PKG=$OLD" "$1/kernels.env" &&
        grep -qxF "NEW_REL=7.3.6-arch1-1" "$1/kernels.env" && grep -qxF "OLD_VER=7.3.5.arch1-2" "$1/kernels.env" &&
        same "$1/$NEW" "$REPO/$NEW" && same "$1/$NEW.sig" "$REPO/$NEW.sig" &&
        same "$1/$OLD" "$SRV/packages/l/linux/$OLD" && same "$1/$OLD.sig" "$SRV/packages/l/linux/$OLD.sig"
}

# Without a cache: as before, nothing cached anywhere.
ok "no cache: fetched" fk "$w/plain"
ok "no cache: kernels.env and the files" kernels_ok "$w/plain"
no "no cache: no cache made" test -e "$CACHE"

# A miss: everything downloaded, checked, then kept with its sha256.
ok "miss: fetched" fk "$w/miss" "$CACHE"
ok "miss: kernels.env and the files" kernels_ok "$w/miss"
ok "miss: the package downloaded" asked "repos/$SNAPSHOT/core/os/x86_64/$NEW"
ok "miss: checked against the database" said "$NEW matches the snapshot's database (network)"
ok "miss: four files kept, with SHA256SUMS" test -f "$CACHE/$NEW" -a -f "$CACHE/$NEW.sig" -a -f "$CACHE/$OLD" -a -f "$CACHE/$OLD.sig"
sums_ok() { # sums_ok DIR [N]: DIR's SHA256SUMS holds its files (N of them)
    (cd -- "$1" && sha256sum -c --quiet SHA256SUMS) || return 1
    [[ -z ${2:-} || $(wc -l <"$1/SHA256SUMS") == "$2" ]]
}
ok "miss: SHA256SUMS holds them" sums_ok "$CACHE" 4

# A hit: the packages from the cache, but core.db and the list downloaded
# and the release checked against core.db all the same.
ok "hit: fetched" fk "$w/hit" "$CACHE"
ok "hit: kernels.env and the files" kernels_ok "$w/hit"
ok "hit: core.db still downloaded" asked "repos/$SNAPSHOT/core/os/x86_64/core.db"
ok "hit: the archive's list still downloaded" asked "packages/l/linux/index.html"
no "hit: the new package not downloaded" asked "repos/$SNAPSHOT/core/os/x86_64/$NEW"
no "hit: the old package not downloaded" asked "packages/l/linux/$OLD"
ok "hit: checked against the database" said "$NEW matches the snapshot's database (cache)"
ok "hit: said it came from the cache" said "$OLD from the cache"

# A damaged cache (a file not matching its SHA256SUMS): dropped, downloaded.
printf 'damaged\n' >"$CACHE/$OLD"
ok "damaged: fetched" fk "$w/damaged" "$CACHE"
ok "damaged: the archive's file used" kernels_ok "$w/damaged"
ok "damaged: said" said "the cached $OLD does not match its SHA256SUMS"
ok "damaged: downloaded again" asked "packages/l/linux/$OLD"
ok "damaged: the cache is whole again" sums_ok "$CACHE" 4
ok "damaged: the cache holds the archive's file" same "$CACHE/$OLD" "$SRV/packages/l/linux/$OLD"

# A cache whose release matches its own SHA256SUMS but not the snapshot's
# database (a cache poisoned, or saved by a broken script): never used.
printf 'another kernel\n' >"$CACHE/$NEW"
(cd "$CACHE" && awk -v n="$NEW" '$2 != n' SHA256SUMS >S && sha256sum "$NEW" >>S && mv S SHA256SUMS)
ok "poisoned: fetched" fk "$w/poisoned" "$CACHE"
ok "poisoned: the archive's release used" kernels_ok "$w/poisoned"
ok "poisoned: said" said "the cached $NEW does not match the snapshot's database"
ok "poisoned: downloaded again" asked "repos/$SNAPSHOT/core/os/x86_64/$NEW"
ok "poisoned: the cache holds the right one again" same "$CACHE/$NEW" "$REPO/$NEW"

# The archive's release not matching its database: refused on a miss, and
# on a hit whose cache does not match either; nothing of it cached.
cp -- "$REPO/$NEW" "$w/good"
printf 'tampered\n' >"$REPO/$NEW"
no "archive wrong, miss: refused" fk "$w/wrong-miss" "$w/cache2"
ok "archive wrong, miss: said" said "$NEW does not match the snapshot's database"
no "archive wrong, miss: not cached" test -e "$w/cache2/$NEW"
printf 'another kernel\n' >"$CACHE/$NEW"
(cd "$CACHE" && awk -v n="$NEW" '$2 != n' SHA256SUMS >S && sha256sum "$NEW" >>S && mv S SHA256SUMS)
no "archive wrong, poisoned hit: refused" fk "$w/wrong-hit" "$CACHE"
no "archive wrong, poisoned hit: nothing of it kept" test -e "$CACHE/$NEW"
sum_of() { # sum_of NAME: SHA256SUMS in the cache has a line for NAME
    local f
    while read -r _ f; do [[ $f == "$1" ]] && return 0; done <"$CACHE/SHA256SUMS"
    return 1
}
no "archive wrong, poisoned hit: no sum of it kept" sum_of "$NEW"
cp -- "$w/good" "$REPO/$NEW"

# Every comparison is a sha256sum, never cmp.
no "fetch-kernels.sh compares with sha256sum only" grep -qwE 'cmp|md5sum' "$ROOT/tests/e2e/fetch-kernels.sh"

# ---- The runner's CPU ----------------------------------------------------
cpu() { # cpu MODEL: host-cpu.sh's row on a two-CPU cpuinfo of MODEL
    printf 'processor\t: 0\nmodel name\t: %s\nprocessor\t: 1\nmodel name\t: %s\n' "$1" "$1" >"$w/cpuinfo"
    CPUINFO=$w/cpuinfo bash "$ROOT/tests/ci/host-cpu.sh"
}
row() { # row NAME MODEL WANT: host-cpu.sh's row for MODEL is WANT
    local got
    got=$(cpu "$2")
    if [[ $got == "$3" ]]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s: %q, not %q\n' "$1" "$got" "$3"; fi
}
T=$'\t'
row "EPYC" "AMD EPYC 7763 64-Core Processor" "cpu${T}AMD EPYC 7763${T}2${T}AMD EPYC 7763 64-Core Processor"
row "Xeon 6975P-C" "Intel(R) Xeon(R) 6975P-C" "cpu${T}Intel Xeon 6975P-C${T}2${T}Intel(R) Xeon(R) 6975P-C"
row "Xeon with a clock" "Intel(R) Xeon(R) Platinum 8370C CPU @ 2.80GHz" "cpu${T}Intel Xeon Platinum 8370C${T}2${T}Intel(R) Xeon(R) Platinum 8370C CPU @ 2.80GHz"
row "a tab in the name" "Odd${T}CPU" "cpu${T}Odd${T}2${T}Odd CPU"
printf 'processor\t: 0\n' >"$w/cpuinfo"
nocpu=$(CPUINFO=$w/cpuinfo bash "$ROOT/tests/ci/host-cpu.sh")
ok "no model name: unknown, one core" test "$nocpu" = "cpu${T}unknown${T}1${T}unknown"
real_row() { # this host's row: one line, four fields, cpu, a class that is not a number
    local out f
    out=$(bash "$ROOT/tests/ci/host-cpu.sh")
    [[ $(wc -l <<<"$out") == 1 ]] || return 1
    IFS=$'\t' read -r -a f <<<"$out"
    ((${#f[@]} == 4)) && [[ ${f[0]} == cpu && -n ${f[1]} && ! ${f[1]} =~ ^[0-9]+$ ]]
}
ok "the real host: one row of four fields, the class not a number" real_row
CPU_LINE="bash \"\$HERE/../ci/host-cpu.sh\" >\"\$WORK/timings.tsv\""
ok "iso-x86_64.sh starts timings.tsv with the CPU row" grep -qF "$CPU_LINE" "$ROOT/tests/e2e/iso-x86_64.sh"
cpu_after_rm() { # the row is written after timings.tsv is emptied, before any VM
    local n=0 line r=0 c=0 v=0
    while IFS= read -r line; do
        n=$((n + 1))
        [[ $line == rm\ -f* && $line == *timings.tsv* ]] && r=$n
        [[ $line == "$CPU_LINE"* ]] && c=$n
        [[ $line == "vm install "* ]] && v=$n
    done <"$ROOT/tests/e2e/iso-x86_64.sh"
    ((r && c && v && r < c && c < v))
}
ok "iso-x86_64.sh: the row after the old timings go, before the install" cpu_after_rm

echo "iso-e2e speed: $PASS passed, $FAIL failed"
((FAIL == 0))
