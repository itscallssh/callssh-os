#!/usr/bin/env bash
# The rows the install left for the first boot with a network (ADR 0045):
# bin/hardware-later and the desktop's bin/hardware-notice, against
# stand-ins for pacman, simurvan update, pacman-repo, systemctl and
# notify-send, with every failure injected: no network, the update failing,
# an update that says it worked but did not, [simurvan-nonfree] not on this
# channel, an unreadable record, the back-off and a new network cutting it
# short. Each run must end 0 (never a failed unit, never a failed boot),
# install nothing outside `simurvan update --add`, and leave a state
# doctor and the notice read. Needs bash, jq, coreutils; no root, no network.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
B=$ROOT/system/usr/share/simurvan/bin
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 12 <<<"$out")"
    fi
}
fails() { ! "$@"; }
has() { grep -qF -- "$2" "$W/$1"; }
hasnt() { ! grep -qF -- "$2" "$W/$1" 2>/dev/null; }
state() { grep -qx -- "$1" "$W/state"; }

W=$(mktemp -d)
trap 'rm -rf -- "$W"' EXIT
mkdir -p "$W/bin" "$W/net"

# pacman -Qq NAME: installed when NAME is a line of $W/installed.
cat >"$W/bin/pacman" <<'EOF'
#!/usr/bin/env bash
[[ $1 == -Qq ]] || { echo "pacman: unexpected $*" >&2; exit 2; }
shift; [[ $1 == -- ]] && shift
grep -qxF -- "$1" "$FAKE/installed"
EOF
# simurvan update --yes --add PKGS: FAKE_UPDATE ok (installs them), fail,
# or lie (says it worked, installs nothing).
cat >"$W/bin/simurvan" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE/simurvan.log"
[[ "$1 $2 $3" == "update --yes --add" ]] || { echo "simurvan: unexpected $*" >&2; exit 2; }
shift 3
case ${FAKE_UPDATE:-ok} in
    ok) printf '%s\n' "$@" >>"$FAKE/installed"; echo "update: done" ;;
    lie) echo "update: done" ;;
    *) echo "error: failed retrieving file 'nvidia-utils' from archive.archlinux.org : Could not resolve host"
       echo "simurvan update: the download failed; nothing changed" >&2; exit 1 ;;
esac
EOF
cat >"$W/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE/systemctl.log"
EOF
cat >"$W/bin/notify-send" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE/notify.log"
echo 7
EOF
cat >"$W/repo" <<'EOF'
#!/usr/bin/env bash
printf 'wanted=%s %s\n' "${SIMURVAN_NONFREE_WANTED:-0}" "$*" >>"$FAKE/repo.log"
if [[ ${SIMURVAN_NONFREE_WANTED:-0} == 1 && ${FAKE_REPO:-ok} != ok ]]; then
    echo "pacman-repo: [simurvan-nonfree] is wanted for the hardware plan (ADR 0045), but it is not published for the stable channel" >&2
    exit 1
fi
EOF
chmod +x "$W/bin"/* "$W/repo"

# The record: an Intel laptop with a Turing GPU whose NVIDIA row waits
# (not in the driver cache), and an applied row that must not be touched.
record() { # record [nonfree]
    local nv='"packages":["nvidia-open","nvidia-utils"],"nonfree":[]'
    [[ ${1:-} == nonfree ]] && nv='"packages":[],"nonfree":["nvidia-580xx","nvidia-580xx-utils"]'
    cat >"$W/record.json" <<EOF
{"format":4,"source":"image","rows":[
 {"row":"intel-gpu","status":"applied","later":false,"packages":["intel-media-driver"],"nonfree":[]},
 {"row":"nvidia","status":"pending","later":true,$nv},
 {"row":"own","status":"pending","later":false,"packages":["never-this"],"nonfree":[]}
],"later":[]}
EOF
}
net() { # net none | eth0 | wlan0
    printf 'Iface\tDestination\tGateway\n' >"$W/net/route"
    : >"$W/net/ipv6_route"
    [[ $1 == none ]] || printf '%s\t00000000\t0102A8C0\n' "$1" >>"$W/net/route"
    printf 'lo\t00000000\t00000000\n' >>"$W/net/route"
}
reset() {
    rm -f "$W"/*.log "$W/state"
    printf 'intel-media-driver\n' >"$W/installed"
}
L() { # run hardware-later at time $1
    env PATH="$W/bin:$PATH" FAKE="$W" SIMURVAN_HW_RECORD="$W/record.json" SIMURVAN_HW_STATE="$W/state" \
        SIMURVAN_HW_NET="$W/net" SIMURVAN_PACMAN_REPO="$W/repo" SIMURVAN_PACMAN_CONF="$W/pacman.conf" \
        SIMURVAN_HW_NOW="$1" bash "$B/hardware-later" >"$W/out" 2>&1
}

check "bin/hardware-later is executable" test -x "$B/hardware-later"
check "bin/hardware-notice is executable" test -x "$B/hardware-notice"

# ---- no network: waits, installs nothing, ends 0
reset; record; net none
check "no network: ends 0" L 1000
check "no network: waiting-network" state status=waiting-network
check "it names what waits" state 'packages=nvidia-open nvidia-utils'
check "nothing installed without a network" fails test -e "$W/simurvan.log"
check "the timer stays" fails test -e "$W/systemctl.log"
check "a row not left for later (own) is never installed" hasnt out never-this

# ---- a network, the update fails: back-off, then a new network cuts it short
net eth0
FAKE_UPDATE=fail; export FAKE_UPDATE
check "the update fails: ends 0" L 2000
check "failed, with pacman's reason" state "error=simurvan update: the download failed; nothing changed"
check "attempt 1, next try in 2 min" bash -c "grep -qx attempts=1 '$W/state' && grep -qx next_try=2120 '$W/state'"
check "it went through simurvan update --add, with the missing packages only" grep -qx 'update --yes --add nvidia-open nvidia-utils' "$W/simurvan.log"
check "the network is recorded" state network=eth0
rm -f "$W/simurvan.log"
check "inside the back-off, same network: nothing tried" L 2060
check "... not even the update" fails test -e "$W/simurvan.log"
check "... and the state is kept" state attempts=1
net wlan0
check "a new network: tried at once" L 2061
check "... the update ran" test -s "$W/simurvan.log"
check "attempt 2, next in 5 min" bash -c "grep -qx attempts=2 '$W/state' && grep -qx next_try=$((2061 + 300)) '$W/state'"
for t in 3 4 5 6 7; do L $((10000 * t)); done
check "the back-off stops growing at 60 min" bash -c "grep -qx attempts=7 '$W/state' && grep -qx next_try=$((70000 + 3600)) '$W/state'"
check "never a disabled timer while it waits" fails grep -q disable "$W/systemctl.log"

# ---- the update says it worked but the package is not there
FAKE_UPDATE=lie
rm -f "$W/state"
check "a lying update: ends 0" L 90000
check "... it is a failure, not done" state status=failed
check "... saying what is missing" state 'error=nvidia-open nvidia-utils not installed after the update'

# ---- success: done, the timer disables itself, a second run is quiet
FAKE_UPDATE=ok
rm -f "$W/state"
check "success: ends 0" L 100000
check "done" state status=done
check "the timer disables itself" grep -qx "disable --now simurvan-hardware-later.timer" "$W/systemctl.log"
check "no [simurvan-nonfree] for Arch's packages" fails test -e "$W/repo.log"
rm -f "$W/simurvan.log"
check "already installed: nothing to do" L 100100
check "... no update" fails test -e "$W/simurvan.log"
check "... still done" state status=done

# ---- [simurvan-nonfree]: wanted for the one update, set back after
reset; record nonfree; net eth0
check "nonfree: ends 0" L 1000
check "the section is wanted before the update" bash -c "head -n1 '$W/repo.log' | grep -qx 'wanted=1 $W/pacman.conf'"
check "and pacman-repo runs again after it (keeps it with the driver)" bash -c "tail -n1 '$W/repo.log' | grep -qx 'wanted=0 $W/pacman.conf'"
check "nonfree installed: done" state status=done
reset; record nonfree; net eth0
FAKE_REPO=refused FAKE_UPDATE=ok
export FAKE_REPO
check "nonfree on a channel without it: ends 0" L 1000
check "... failed, saying why" bash -c "grep -q '^error=\[simurvan-nonfree\] cannot be read on this channel: pacman-repo: ' '$W/state'"
check "... no update tried" fails test -e "$W/simurvan.log"
check "... and the section set back" bash -c "tail -n1 '$W/repo.log' | grep -qx 'wanted=0 $W/pacman.conf'"
unset FAKE_REPO
FAKE_UPDATE=fail
reset; record nonfree; net eth0
check "nonfree update fails: ends 0" L 1000
check "... the section is set back without the driver" bash -c "tail -n1 '$W/repo.log' | grep -qx 'wanted=0 $W/pacman.conf'"

# ---- the record cannot be read, or is not there
reset; printf 'not json' >"$W/record.json"
check "an unreadable record: ends 0" L 1000
check "... error, said" bash -c "grep -qx status=error '$W/state' && grep -q '^error=the hardware plan record cannot be read' '$W/state'"
check "... nothing installed" fails test -e "$W/simurvan.log"
rm -f "$W/record.json"
check "no record: ends 0 and disables the timer" bash -c "$(declare -f L); W='$W' B='$B'; L 1000 && grep -qx 'disable --now simurvan-hardware-later.timer' '$W/systemctl.log'"

# ---- the notice: what, why, the one thing to do; quiet when nothing waits
N() {
    env PATH="$W/bin:$PATH" FAKE="$W" SIMURVAN_HW_RECORD="$W/record.json" SIMURVAN_HW_STATE="$W/state" \
        SIMURVAN_HW_NOTICE_ONCE=1 bash "$B/hardware-notice"
}
reset; record; net none; FAKE_UPDATE=fail
L 1000
check "notice: waiting for a network" N
check "... names the driver in words, says it installs on its own" bash -c "grep -q 'Drivers are waiting for a network' '$W/notify.log' && grep -q 'the NVIDIA graphics driver' '$W/notify.log' && grep -q 'nothing to type' '$W/notify.log'"
printf 'intel-media-driver\n' >"$W/installed"
cat >"$W/record.json" <<'EOF'
{"format":4,"rows":[{"row":"marvell-wifi","status":"pending","later":true,"packages":["linux-firmware-marvell"],"nonfree":[]}]}
EOF
rm -f "$W/state" "$W/notify.log"
L 1000
check "notice: Marvell Wi-Fi" N
check "... says to use a cable or a phone over USB" bash -c "grep -q 'Marvell card' '$W/notify.log' && grep -q 'USB tethering' '$W/notify.log'"
net eth0; L 2000; rm -f "$W/notify.log"
check "notice: failed, when it tries again" N
check "... says it tries again" grep -q 'Drivers will try again' "$W/notify.log"
FAKE_UPDATE=ok; net eth0; rm -f "$W/state"; L 3000; rm -f "$W/notify.log"
check "notice: done" N
check "... says to restart" grep -q 'Restart the computer' "$W/notify.log"
cat >"$W/record.json" <<'EOF'
{"format":4,"rows":[{"row":"intel-gpu","status":"applied","later":false,"packages":["intel-media-driver"],"nonfree":[]}]}
EOF
rm -f "$W/notify.log"
check "notice: nothing waits, it ends at once and says nothing" bash -c "$(declare -f N); W='$W' B='$B'; N && ! test -e '$W/notify.log'"

# ---- the units: never on the boot's path, never a failed unit
U=$ROOT/system/usr/lib/systemd/system
check "the service is oneshot, started by its timer only" bash -c "grep -qx 'Type=oneshot' '$U/simurvan-hardware-later.service' && ! grep -q '^WantedBy' '$U/simurvan-hardware-later.service'"
check "it waits for an unfinished update to be undone first" grep -q '^After=.*simurvan-update-recover.service' "$U/simurvan-hardware-later.service"
check "the timer: a minute after boot, then every minute after a run" bash -c "grep -qx 'OnBootSec=1min' '$U/simurvan-hardware-later.timer' && grep -qx 'OnUnitInactiveSec=1min' '$U/simurvan-hardware-later.timer' && grep -qx 'WantedBy=timers.target' '$U/simurvan-hardware-later.timer'"
check "the desktop starts the notice" grep -qF 'hl.exec_cmd("/usr/share/simurvan/bin/hardware-notice")' "$ROOT/system/usr/share/simurvan/hypr/autostart.lua"
check "every exit of hardware-later is 0" bash -c "! grep -E 'exit [1-9]' '$B/hardware-later'"

printf 'hardware later: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
