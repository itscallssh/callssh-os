# shellcheck shell=bash
# Every boot of the installed system in the ISO E2E keeps its own journal
# (iso-x86_64.sh, iso-guest.sh). Test-only: nothing here is on the image.
#
# A run's logs had the serial console and the guest's own log, but not the
# journal of the boot that went wrong, so a shutdown or a unit that never
# finished could not be quoted from systemd's own words (PR #124: whether
# plymouth-quit timed out on boot 12 was only guessed). Now:
#
# Guest (iso-guest.sh, sourced from /root/e2e):
#   e2e_journal_keep     every few seconds while the test runs, journald
#                        writes its files to the @log disk (journalctl
#                        --sync): a boot cut short by a power cut, a panic
#                        or the runner's time limit loses at most those
#                        seconds of its persistent journal.
#   e2e_boot_record D N  before the boot ends (next_boot, finish, the power
#                        cut of boot 2): what systemd still had to do (its
#                        jobs, failed units, the boot screen's and the
#                        login's units with their times) and this boot's
#                        journal, as D/N.log on the @log disk.
#
# Runner (iso-x86_64.sh, sourced), after the VMs stopped:
#   e2e_journal_export OUT ROOT JDIR
#                        every boot of the chain's persistent journal,
#                        shutdowns and boots that ended unexpectedly
#                        included, read by the guest's own journalctl
#                        (chroot into ROOT, the installed root, with the
#                        journal at JDIR inside it: the host's journalctl
#                        may be older than the files' format); the host's
#                        own journalctl only when that cannot run.
#
# Stand-ins for tests (tests/e2e_journal_test.sh): E2E_PROC replaces /proc;
# E2E_SUDO is the runner's way to be root ("sudo -n"; empty in tests).

# The units whose start and end a record gives in monotonic microseconds:
# the boot screen (Plymouth) up to the login screen (greetd), ADR 0040.
E2E_JOURNAL_UNITS=(plymouth-start.service plymouth-quit.service plymouth-quit-wait.service greetd.service)
E2E_JOURNAL_PROPS=Id,ActiveState,SubState,Result,ExecMainStartTimestampMonotonic,ExecMainExitTimestampMonotonic,InactiveExitTimestampMonotonic,ActiveEnterTimestampMonotonic

e2e_journal_keep() { # e2e_journal_keep [SECONDS]: journald's files to disk every SECONDS (5), in the background
    local every=${1:-5}
    (
        while sleep "$every"; do
            journalctl --sync >/dev/null 2>&1
        done
    ) </dev/null >/dev/null 2>&1 &
}

e2e_boot_record() { # e2e_boot_record DIR NAME: this boot's state and journal as DIR/NAME.log; never fails the test
    local dir=$1 name=$2 proc=${E2E_PROC:-/proc} f
    f=$dir/$name.log
    mkdir -p -- "$dir" 2>/dev/null || return 0
    journalctl --sync >/dev/null 2>&1
    {
        printf '# boot_id %s\n' "$(cat "$proc/sys/kernel/random/boot_id" 2>/dev/null)"
        printf '# cmdline %s\n' "$(cat "$proc/cmdline" 2>/dev/null)"
        printf '# uptime %s s\n' "$(cut -d' ' -f1 "$proc/uptime" 2>/dev/null)"
        echo '--- systemctl list-jobs'
        systemctl list-jobs --no-pager 2>&1
        echo '--- systemctl --failed'
        systemctl --failed --no-pager 2>&1
        echo "--- systemctl show (monotonic microseconds)"
        systemctl show -p "$E2E_JOURNAL_PROPS" "${E2E_JOURNAL_UNITS[@]}" 2>&1
        echo '--- journalctl -b -o short-monotonic'
        journalctl -b -o short-monotonic --no-pager 2>&1
    } >"$f.part" 2>&1
    mv -f -- "$f.part" "$f" 2>/dev/null || return 0
    sync -f "$f" 2>/dev/null || sync
    return 0
}

e2e_journal_export() { # e2e_journal_export OUT ROOT JDIR: every boot in the persistent journal; 0 when one reader read it
    local out=$1 root=$2 jdir=$3 rel
    local -a sudo=()
    [[ -n ${E2E_SUDO:-} ]] && read -r -a sudo <<<"$E2E_SUDO"
    rel=/${jdir#"$root"}
    rel=${rel//\/\//\/}
    # The guest's own journalctl, inside its root.
    if "${sudo[@]}" chroot "$root" journalctl -D "$rel" --list-boots --no-pager >"$out.boots" 2>"$out.err" &&
        "${sudo[@]}" chroot "$root" journalctl -D "$rel" -o short-monotonic --no-pager >"$out.body" 2>>"$out.err" &&
        [[ -s $out.body ]]; then
        { echo "# read by the guest's journalctl (chroot $root, -D $rel)"; echo '--- journalctl --list-boots'; cat -- "$out.boots"; cat -- "$out.body"; } >"$out"
        rm -f -- "$out.boots" "$out.body" "$out.err"
        return 0
    fi
    # The host's, when the guest's cannot run here.
    local why
    why=$(tr '\n' ' ' <"$out.err" 2>/dev/null | cut -c1-300)
    if "${sudo[@]}" journalctl -D "$jdir" --list-boots --no-pager >"$out.boots" 2>"$out.err" &&
        "${sudo[@]}" journalctl -D "$jdir" -o short-monotonic --no-pager >"$out.body" 2>>"$out.err" &&
        [[ -s $out.body ]]; then
        { echo "# read by the host's journalctl (-D $jdir); the guest's could not run: $why"; echo '--- journalctl --list-boots'; cat -- "$out.boots"; cat -- "$out.body"; } >"$out"
        rm -f -- "$out.boots" "$out.body" "$out.err"
        return 0
    fi
    { echo "# no journal read: the guest's journalctl: $why; the host's: $(tr '\n' ' ' <"$out.err" 2>/dev/null | cut -c1-300)"; } >"$out"
    rm -f -- "$out.boots" "$out.body" "$out.err"
    return 1
}
