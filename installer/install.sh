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

# snapper for / in the layout `callssh update` and `rollback` need: the
# snapshots in the separate subvolume @snapshots, mounted at /.snapshots by
# name (Arch wiki, Snapper: "Configuration of snapper and mount point").
step_snapper_config() {
    if sudo snapper -c root list >/dev/null 2>&1; then
        log_dim "snapper root config already exists"
        if [[ $(findmnt -no FSROOT /.snapshots 2>/dev/null) != /@snapshots ]]; then
            log_warn "/.snapshots is not the subvolume @snapshots: callssh update and rollback will refuse to run (see callssh doctor)"
        fi
        return 0
    fi
    if [[ $(findmnt -no FSROOT / 2>/dev/null) != /@ ]]; then
        log_err "/ is not the btrfs subvolume @; rollback needs the @ layout (install from the callssh ISO)"
        return 1
    fi
    local dev uuid top
    dev=$(findmnt -nvo SOURCE /)
    uuid=$(findmnt -no UUID /)
    run sudo snapper -c root create-config /
    # create-config made a nested .snapshots inside @; snapshots must live
    # outside @ so replacing @ keeps them.
    run sudo btrfs subvolume delete /.snapshots
    top=$(mktemp -d)
    run sudo mount -t btrfs -o subvolid=5 -- "$dev" "$top"
    if [[ ! -d $top/@snapshots ]]; then
        run sudo btrfs subvolume create "$top/@snapshots"
    fi
    run sudo umount -- "$top"
    rmdir -- "$top"
    run sudo install -d -m 750 /.snapshots
    if ! grep -qE '[[:space:]]/\.snapshots[[:space:]]' /etc/fstab; then
        append_fstab "UUID=$uuid	/.snapshots	btrfs	rw,noatime,subvol=/@snapshots	0 0"
    fi
    run sudo mount /.snapshots
    run sudo chmod 750 /.snapshots
    # Mount by name only: a restored @ is a new subvolume with a new id.
    run sudo sed -i -E '/[[:space:]]btrfs[[:space:]]/ { s/,subvolid=[0-9]+//g; s/subvolid=[0-9]+,//g }' /etc/fstab
}

append_fstab() {
    if ((DRY_RUN)); then
        log_dim "\$ append to /etc/fstab: $1"
        return 0
    fi
    printf '%s\n' "$1" | sudo tee -a /etc/fstab >/dev/null
}

# Every snapshot must carry the kernel that matches its modules: install the
# pacman hook that copies /boot into @, and take the first copy. Then the
# update journal's two companions: the snapper filter that keeps undochange
# away from the journal (callssh update refuses to run without it), and the
# boot service that finishes an update cut off by a crash.
step_boot_copy() {
    local files="$INSTALLER_DIR/../iso/rootfs/etc"
    run sudo install -Dm644 "$files/snapper/filters/callssh.txt" /etc/snapper/filters/callssh.txt
    run sudo install -Dm644 "$files/systemd/system/callssh-update-recover.service" \
        /etc/systemd/system/callssh-update-recover.service
    run sudo systemctl enable callssh-update-recover.service
    if ! command -v callssh >/dev/null 2>&1; then
        log_warn "callssh is not installed yet; the /boot copy starts once it is"
        return 0
    fi
    run sudo install -Dm644 "$files/pacman.d/hooks/95-callssh-boot-backup.hook" \
        /etc/pacman.d/hooks/95-callssh-boot-backup.hook
    run sudo callssh boot backup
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
    run_step snapper-config step_snapper_config "configure snapper for / (@snapshots)"
    run_step boot-copy step_boot_copy "keep a copy of the kernel files in every snapshot"
    run_step post-snapshot step_post_snapshot "snapshot the freshly installed base"

    log_ok "done. Next: callssh doctor"
}

# Allow tests to source this file without running main.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
