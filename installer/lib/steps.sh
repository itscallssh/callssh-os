# shellcheck shell=bash
# A tiny resumable step runner.
#
# Each step is a function. Completed steps are recorded in a state file, so a
# run that was interrupted resumes where it stopped and a finished install is
# a no-op. Steps must also be idempotent on their own: the state file is an
# optimisation, never the only guard.

: "${SIMURVAN_STATE_DIR:=${XDG_STATE_HOME:-$HOME/.local/state}/simurvan}"
SIMURVAN_STATE_FILE="$SIMURVAN_STATE_DIR/install.done"
: "${DRY_RUN:=0}"

step_is_done() {
    [[ -f $SIMURVAN_STATE_FILE ]] && grep -qxF -- "$1" "$SIMURVAN_STATE_FILE"
}

step_mark_done() {
    mkdir -p -- "$SIMURVAN_STATE_DIR"
    printf '%s\n' "$1" >>"$SIMURVAN_STATE_FILE"
}

# run_step <id> <function> <description>
run_step() {
    local id=$1 fn=$2 desc=$3
    if step_is_done "$id"; then
        log_dim "skip  $id ($desc): already done"
        return 0
    fi
    if ((DRY_RUN)); then
        log_info "would run: $id: $desc"
        return 0
    fi
    log_info "$id: $desc"
    if ! "$fn"; then
        log_err "$id failed; fix the problem and run the installer again to resume"
        return 1
    fi
    step_mark_done "$id"
    log_ok "$id"
}

# Run a command, or print it in dry-run mode.
run() {
    if ((DRY_RUN)); then
        log_dim "\$ $*"
        return 0
    fi
    "$@"
}
