#!/usr/bin/env bash
# shellcheck shell=bash
# Shared by the runners that boot the live ISO with script= (dualboot-,
# gpu-, iso-, lowmem-, migrate- and refuse-x86_64.sh). Sourced; defines
# functions only.
#
#   e2e_live_script NAME DEST   live-lib.sh, then NAME-live.sh, as DEST: the
#                               one live.sh the guest's script= fetches
#   e2e_serve DIR LOG           the guest's files over HTTP on port 8000;
#                               returns once the server answers, so no boot
#                               starts before it (stopped at exit)
#   e2e_time_limit NAME RC LIMIT VAR [LOG]
#                               after `timeout LIMIT qemu…` ended with RC:
#                               when the limit stopped the VM, say so on the
#                               runner's output (and LOG), naming the
#                               variable that sets it

E2E_LIB_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
E2E_HTTP_PID=''

e2e_live_script() {
    local src=$E2E_LIB_DIR/$1-live.sh dest=$2
    [[ -f $src ]] || { printf 'error: no %s\n' "$src" >&2; return 1; }
    { cat -- "$E2E_LIB_DIR/live-lib.sh"; printf '\n# ----- %s -----\n' "$1-live.sh"; cat -- "$src"; } >"$dest"
    chmod 755 -- "$dest"
}

e2e_serve() {
    local dir=$1 log=$2 _
    python3 -m http.server 8000 --bind 127.0.0.1 --directory "$dir" >"$log" 2>&1 &
    E2E_HTTP_PID=$!
    trap 'kill "$E2E_HTTP_PID" 2>/dev/null || true' EXIT
    # The server is up when it answers for live.sh. A HEAD request, so the
    # log's GET lines are the guest's alone (http.log then says whether
    # the guest ever asked).
    for _ in $(seq 1 100); do
        if curl -fsS -I -o /dev/null --max-time 2 http://127.0.0.1:8000/live.sh 2>/dev/null; then
            printf '==> the test files are served on port 8000 (log: %s)\n' "$log"
            return 0
        fi
        kill -0 "$E2E_HTTP_PID" 2>/dev/null || break
        sleep 0.1
    done
    printf 'error: the HTTP server for the guest did not answer on port 8000: %s\n' "$(tail -n 5 -- "$log" 2>&1)" >&2
    return 1
}

e2e_time_limit() {
    local name=$1 rc=$2 limit=$3 var=$4 log=${5:-}
    ((rc == 124)) || return 0
    local line="E2E: FAIL $name: the VM did not power off within its limit of $limit s ($var)"
    if [[ -n $log ]]; then
        printf '%s\n' "$line" | tee -a "$log"
    else
        printf '%s\n' "$line"
    fi
}
