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
