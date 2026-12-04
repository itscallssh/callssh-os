# shellcheck shell=bash
# How the ISO's two big files are compressed (ADR 0037), sourced by
# iso/build.sh and iso/make-image.sh:
#
#   release  the live root (squashfs) in xz with the x86 filter, the
#            system image in zstd -19: the smallest ISO, the one under
#            GitHub's 2 GiB limit for a release file. The default, and the
#            only profile a signed or released ISO may carry.
#   fast     both in zstd at level 6: the same files, stored larger and
#            built in seconds instead of about ten minutes. Pull request
#            checks only (.github/workflows/iso-e2e.yml).
#
# iso_compression NAME sets SFS_COMP (the compressor unsquashfs -s names),
# SFS_OPTS (mkarchiso's airootfs_image_tool_options) and IMAGE_ZSTD_LEVEL;
# any other name is refused. iso/profile/profiledef.sh holds the release
# SFS_OPTS (tests/iso_test.sh keeps them equal).

# shellcheck disable=SC2034  # read by the scripts that source this file
iso_compression() {
    case ${1:-} in
        release)
            SFS_COMP=xz
            SFS_OPTS=('-comp' 'xz' '-Xbcj' 'x86' '-b' '1M' '-Xdict-size' '1M')
            IMAGE_ZSTD_LEVEL=19
            ;;
        fast)
            SFS_COMP=zstd
            SFS_OPTS=('-comp' 'zstd' '-Xcompression-level' '6' '-b' '1M')
            IMAGE_ZSTD_LEVEL=6
            ;;
        *)
            printf 'iso: SIMURVAN_ISO_COMPRESSION is release or fast, not "%s"\n' "${1:-}" >&2
            return 1
            ;;
    esac
    ISO_COMPRESSION=$1
}

# iso_profile_sfs PROFILEDEF: a copy of iso/profile/profiledef.sh made to
# carry the chosen profile's squashfs options (the release ones are already
# there), then read back as archiso will read it.
iso_profile_sfs() {
    local f=$1 line
    printf -v line 'airootfs_image_tool_options=(%s)' "${SFS_OPTS[*]@Q}"
    [[ $(grep -c '^airootfs_image_tool_options=' "$f") == 1 ]] || return 1
    sed -i "s|^airootfs_image_tool_options=.*\$|$line|" "$f" || return 1
    # shellcheck disable=SC2016  # expanded by the inner bash
    [[ $(bash -c 'declare -A file_permissions; source "$1"; echo "${airootfs_image_tool_options[*]}"' _ "$f") == "${SFS_OPTS[*]}" ]]
}

# iso_size_check PROFILE BYTES MARGIN_MIB: whether an ISO of BYTES may be
# kept (ADR 0045). A release ISO must be under GitHub's 2 GiB (2048 MiB)
# limit for one release file by at least MARGIN_MIB (iso/driver-cache.conf),
# so a snapshot move that grows it fails the build while there is still
# room to decide what to drop; a fast one must fit the 3 GiB stick of its
# medium test (2900 MiB, ADR 0037). Prints the verdict with the room left;
# returns 1 when it may not be kept.
iso_size_check() {
    local profile=$1 bytes=$2 margin=${3:-}
    local mib=$((bytes >> 20)) limit
    case $profile in
        release)
            [[ $margin =~ ^[0-9]+$ ]] || { printf 'iso: no margin given for a release ISO\n' >&2; return 1; }
            limit=2048
            if ((bytes >= limit << 20)); then
                printf "the ISO is %s bytes (%s MiB): over GitHub's 2 GiB limit for a release file\n" "$bytes" "$mib"
                return 1
            fi
            if ((bytes > (limit - margin) << 20)); then
                printf "the ISO is %s MiB: %s MiB under GitHub's 2 GiB limit, less than the %s MiB margin (iso/driver-cache.conf, ADR 0045); make room before it grows past the limit\n" \
                    "$mib" "$(((limit << 20) - bytes >> 20))" "$margin"
                return 1
            fi
            printf "the ISO is %s MiB (release compression), %s MiB under GitHub's 2 GiB limit (margin %s MiB)\n" \
                "$mib" "$(((limit << 20) - bytes >> 20))" "$margin"
            ;;
        fast)
            if ((bytes >= 2900 << 20)); then
                printf "the fast ISO is %s bytes: over the 2900 MiB its medium test's 3 GiB stick holds\n" "$bytes"
                return 1
            fi
            printf 'the ISO is %s MiB (fast compression)\n' "$mib"
            ;;
        *)
            printf 'iso: unknown profile "%s"\n' "$profile" >&2
            return 1
            ;;
    esac
}
