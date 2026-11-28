#!/bin/bash
# Validate one staged release binary: it must exist, be non-empty and carry
# the object format and machine architecture its artifact name promises.
# Byte-level checks only (od is everywhere), so the same script runs on the
# macOS builder, the Linux builders and the Ubuntu release job that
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

magic=$(od -An -tx1 -N4 "$file" | tr -d ' \n')

case "$platform" in
    macos-arm64)
        # Thin Mach-O arm64: magic cf fa ed fe (0xfeedfacf little-endian)
        # with cputype arm64 (0x0100000c little-endian) at offset 4.
        # Universal binaries (ca fe ba be, or ca fe ba bf for 64-bit
        # offsets) must contain an arm64 slice; a fat file is not proof of
        # any particular architecture by itself.
        case "$magic" in
            cffaedfe)
                cputype=$(od -An -tx1 -j4 -N4 "$file" | tr -d ' \n')
                if [ "$cputype" != "0c000001" ]; then
                    echo "$file: Mach-O cputype $cputype is not arm64" >&2
                    exit 1
                fi
                ;;
            cafebabe|cafebabf)
                entry_size=20
                [ "$magic" = cafebabe ] || entry_size=32
                count_hex=$(od -An -tx1 -j4 -N4 "$file" | tr -d ' \n')
                if [ "${#count_hex}" -ne 8 ]; then
                    echo "$file: truncated fat Mach-O header" >&2
                    exit 1
                fi
                count=$((16#$count_hex))
                if [ "$count" -lt 1 ] || [ "$count" -gt 64 ]; then
                    echo "$file: implausible fat Mach-O slice count $count" >&2
                    exit 1
                fi
                found=0
                for ((index = 0; index < count; index++)); do
                    arch_offset=$((8 + index * entry_size))
                    cputype=$(od -An -tx1 -j"$arch_offset" -N4 "$file" | tr -d ' \n')
                    if [ "$cputype" = "0100000c" ]; then
                        found=1
                        break
                    fi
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
