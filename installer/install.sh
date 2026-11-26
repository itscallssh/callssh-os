#!/usr/bin/env bash
# callssh OS installer (alpha).
#
#   ./install.sh --dry-run   show every step without changing anything
#   ./install.sh             install, asking for confirmation first
#   ./install.sh --yes       install without the confirmation prompt
#
# Safety rules this script follows:
#   * Nothing is changed until every preflight check passes.
#   * A snapshot of / is taken before the first change (when snapper exists).
#   * Every step is idempotent and recorded, so a re-run resumes safely.
#   * It never partitions, formats or touches the bootloader.

set -Eeuo pipefail
shopt -s inherit_errexit

INSTALLER_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
readonly INSTALLER_DIR
VERSION="0.0.1-alpha"

# shellcheck source=lib/log.sh
source "$INSTALLER_DIR/lib/log.sh"
# shellcheck source=lib/preflight.sh
source "$INSTALLER_DIR/lib/preflight.sh"
# shellcheck source=lib/steps.sh
source "$INSTALLER_DIR/lib/steps.sh"

trap 'log_err "unexpected error on line $LINENO (exit $?)"' ERR

usage() {
    awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"
}

ASSUME_YES=0
parse_args() {
    while (($#)); do
        case $1 in
            --dry-run) DRY_RUN=1 ;;
            -y | --yes) ASSUME_YES=1 ;;
            -h | --help) usage; exit 0 ;;
            --version) echo "$VERSION"; exit 0 ;;
            *) log_err "unknown option: $1"; usage >&2; exit 2 ;;
        esac
        shift
    done
}

# Read the package list, dropping comments and blank lines.
read_packages() {
    local line
    while IFS= read -r line || [[ -n $line ]]; do
        line=${line%%#*}
        line=${line//[[:space:]]/}
        [[ -n $line ]] && printf '%s\n' "$line"
    done <"$INSTALLER_DIR/packages/base.txt"
}

step_pre_snapshot() {
    if ! command -v snapper >/dev/null 2>&1 || ! sudo snapper -c root list >/dev/null 2>&1; then
        log_warn "no snapper root config yet; the first snapshot is taken after setup"
        return 0
    fi
    run sudo snapper -c root create --description "callssh: before install" --cleanup-algorithm number
}

step_packages() {
    local -a pkgs
    mapfile -t pkgs < <(read_packages)
    run sudo pacman -S --needed --noconfirm "${pkgs[@]}"
}

step_snapper_config() {
    if sudo snapper -c root list >/dev/null 2>&1; then
        log_dim "snapper root config already exists"
        return 0
    fi
    run sudo snapper -c root create-config /
}

step_post_snapshot() {
    run sudo snapper -c root create --description "callssh: base installed" --cleanup-algorithm number
}

main() {
    parse_args "$@"
    log_info "callssh OS installer $VERSION$( ((DRY_RUN)) && printf ' (dry run)')"

    preflight_all || exit 1

    if ((!DRY_RUN && !ASSUME_YES)); then
        local answer
        read -r -p "Install callssh OS base on this machine? [y/N] " answer
        [[ $answer == [yY] || $answer == [yY][eE][sS] ]] || { log_info "nothing changed"; exit 0; }
    fi

    run_step pre-snapshot step_pre_snapshot "snapshot / before changing anything"
    run_step packages step_packages "install base packages"
    run_step snapper-config step_snapper_config "configure snapper for /"
    run_step post-snapshot step_post_snapshot "snapshot the freshly installed base"

    log_ok "done. Next: callssh doctor"
}

# Allow tests to source this file without running main.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
