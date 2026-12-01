#!/bin/bash
# Validate one staged release binary: it must exist, be non-empty and carry
# the executable object format and machine architecture its artifact name
# promises. Byte-level checks only (od is everywhere), so the same script
# runs on the macOS builder, the Linux builders and the Ubuntu release job that
# re-validates every downloaded artifact before it is published.
#
# Usage: validate_binary.sh <file> <platform>
#   platform: macos-arm64 | linux-x86_64 | linux-aarch64
set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "usage: validate_binary.sh <file> <platform>" >&2
    exit 2
fi
file=$1
platform=$2

[ -f "$file" ] || { echo "$file: missing" >&2; exit 1; }
[ -s "$file" ] || { echo "$file: empty" >&2; exit 1; }

hex_at() {
    od -An -tx1 -j"$2" -N"$3" "$1" | tr -d ' \n'
}

# Mach-O fat headers are big-endian. Reject hex numbers too large for the
# shell's signed arithmetic rather than letting them wrap into a negative
# offset that later arithmetic could misread as in bounds; release binaries
# are orders of magnitude below this limit.
big_endian_decimal() {
    normalized=$(printf '%s' "$1" | sed 's/^0*//')
    [ -n "$normalized" ] || normalized=0
    case "$normalized" in
        *[!0-9a-f]*) return 1 ;;
    esac
    if [ "${#normalized}" -gt 15 ]; then
        return 1
    fi
    printf '%d\n' "$((16#$normalized))"
}

file_size() {
    stat -c %s "$1" 2>/dev/null || stat -f %z "$1"
}

# Validate one little-endian 64-bit Mach-O executable header. The release
# artifact is a command-line executable, so merely finding an arm64 object
# file, dynamic library or malformed slice with the right magic is not
# validation evidence: filetype MH_EXECUTE (2) is required as well.
validate_macho64_executable() {
    file=$1
    offset=$2
    label=$3
    slice_magic=$(hex_at "$file" "$offset" 4)
    if [ "$slice_magic" != "cffaedfe" ]; then
        echo "$file: $label is not a 64-bit Mach-O binary (magic $slice_magic)" >&2
        exit 1
    fi
    cputype=$(hex_at "$file" $((offset + 4)) 4)
    if [ "$cputype" != "0c000001" ]; then
        echo "$file: $label Mach-O cputype $cputype is not arm64" >&2
        exit 1
    fi
    filetype=$(hex_at "$file" $((offset + 12)) 4)
    if [ "$filetype" != "02000000" ]; then
        echo "$file: $label Mach-O filetype $filetype is not an executable" >&2
        exit 1
    fi
}

magic=$(hex_at "$file" 0 4)

case "$platform" in
    macos-arm64)
        # Thin Mach-O arm64: magic cf fa ed fe (0xfeedfacf little-endian)
        # with cputype arm64 (0x0100000c little-endian) at offset 4.
        # Universal binaries (ca fe ba be, or ca fe ba bf for 64-bit
        # offsets) must contain a complete executable arm64 slice; a fat
        # header naming arm64 is not proof that the slice exists or is an
        # executable.
        case "$magic" in
            cffaedfe)
                validate_macho64_executable "$file" 0 "thin"
                ;;
            cafebabe|cafebabf)
                entry_size=20
                offset_width=4
                size_offset_delta=12
                size_width=4
                if [ "$magic" = cafebabf ]; then
                    entry_size=32
                    offset_width=8
                    size_offset_delta=16
                    size_width=8
                fi
                count_hex=$(hex_at "$file" 4 4)
                if [ "${#count_hex}" -ne 8 ]; then
                    echo "$file: truncated fat Mach-O header" >&2
                    exit 1
                fi
                if ! count=$(big_endian_decimal "$count_hex"); then
                    echo "$file: invalid fat Mach-O slice count $count_hex" >&2
                    exit 1
                fi
                if [ "$count" -lt 1 ] || [ "$count" -gt 64 ]; then
                    echo "$file: implausible fat Mach-O slice count $count" >&2
                    exit 1
                fi
                total_size=$(file_size "$file")
                found=0
                for ((index = 0; index < count; index++)); do
                    arch_offset=$((8 + index * entry_size))
                    cputype=$(hex_at "$file" "$arch_offset" 4)
                    if [ "$cputype" != "0100000c" ]; then
                        continue
                    fi
                    slice_offset_hex=$(hex_at "$file" $((arch_offset + 8)) "$offset_width")
                    slice_size_hex=$(hex_at "$file" $((arch_offset + size_offset_delta)) "$size_width")
                    if [ "${#slice_offset_hex}" -ne $((offset_width * 2)) ] ||
                       [ "${#slice_size_hex}" -ne $((size_width * 2)) ]; then
                        echo "$file: truncated fat Mach-O arm64 slice entry" >&2
                        exit 1
                    fi
                    if ! slice_offset=$(big_endian_decimal "$slice_offset_hex") ||
                       ! slice_size=$(big_endian_decimal "$slice_size_hex"); then
                        echo "$file: implausible fat Mach-O arm64 slice bounds" >&2
                        exit 1
                    fi
                    if [ "$slice_size" -lt 16 ] ||
                       [ $((slice_offset + slice_size)) -gt "$total_size" ]; then
                        echo "$file: fat Mach-O arm64 slice is truncated" >&2
                        exit 1
                    fi
                    validate_macho64_executable "$file" "$slice_offset" "arm64 slice"
                    found=1
                    break
                done
                if [ "$found" -ne 1 ]; then
                    echo "$file: fat Mach-O contains no arm64 slice" >&2
                    exit 1
                fi
                ;;
            *)
                echo "$file: not a Mach-O binary (magic $magic)" >&2
                exit 1
                ;;
        esac
        ;;
    linux-x86_64|linux-aarch64)
        if [ "$magic" != "7f454c46" ]; then
            echo "$file: not an ELF binary (magic $magic)" >&2
            exit 1
        fi
        # e_machine, two little-endian bytes at offset 18:
        # 62 (x86-64) is 3e 00, 183 (aarch64) is b7 00.
        machine=$(od -An -tx1 -j18 -N2 "$file" | tr -d ' \n')
        case "$platform" in
            linux-x86_64) want=3e00 ;;
            linux-aarch64) want=b700 ;;
        esac
        if [ "$machine" != "$want" ]; then
            echo "$file: ELF machine $machine, expected $want" >&2
            exit 1
        fi
        # Type at offset 16 must be EXEC (02 00) or DYN (03 00, PIE).
        type=$(od -An -tx1 -j16 -N2 "$file" | tr -d ' \n')
        case "$type" in
            0200|0300) ;;
            *)
                echo "$file: ELF type $type is not an executable" >&2
                exit 1
                ;;
        esac
        ;;
    *)
        echo "unknown platform '$platform'" >&2
        exit 2
        ;;
esac

echo "$file: valid $platform binary"
