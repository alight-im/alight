#!/bin/sh
# Compile TarwinMMVirt and TarwinMMVirtReclaim as freestanding Embedded Swift
# with heap allocation disabled for every Tarwin target, and hold both to
# Tarwin section 8.1's kernel profile: TARWIN-K0001 context discipline,
# TARWIN-K0002 recursion, TARWIN-K0003 unsafe invariants, the
# floating-point/vector object rule and the unwind-table rule. Their memory
# dependencies are compiled as the kernel compiles them so the fault and
# reclamation coordination modules type-check exactly as they do in the
# kernel; those dependencies' own gates hold them to the profile. This does
# not link or boot a kernel.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
kcore=$(CDPATH= cd -- "$root/kcore" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
compiler=${SWIFTC:-swiftc}

if [ -n "${TARWIN_KERNEL_CHECK_TOOL:-}" ]; then
    tool=$TARWIN_KERNEL_CHECK_TOOL
else
    scratch=${TARWIN_KERNEL_CHECK_SCRATCH:-$out/build}
    nice -n 10 swift build -j 2 --package-path "$kcore" --scratch-path "$scratch" \
        --product tarwin-kernel-check >"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
    tool=$(swift build --package-path "$kcore" --scratch-path "$scratch" --show-bin-path)/tarwin-kernel-check
fi

embedded() { # target, module, source folder, further swiftc arguments...
    target=$1 module=$2 sources=$3; shift 3
    nice -n 10 "$compiler" \
        -target "$target" -wmo -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-experimental-feature Volatile \
        -enable-builtin-module \
        -I "$out/$target" -module-name "$module" "$@" "$sources"/*.swift
}

imported() { # target, module, source folder
    target=$1 module=$2 sources=$3
    embedded "$target" "$module" "$sources" -O -no-allocations \
        -emit-module -emit-module-path "$out/$target/$module.swiftmodule" \
        -c -o "$out/$target/$module.o" 2>"$out/$target/$module.log" \
        || { cat "$out/$target/$module.log" >&2; exit 1; }
}

held() { # target, module, source folder
    target=$1 module=$2 sources=$3
    stage=$out/$target
    embedded "$target" "$module" "$sources" -strict-memory-safety \
        -emit-silgen -Xllvm -sil-print-debuginfo -o "$stage/$module.sil" \
        2>"$stage/$module.profile.log" || { cat "$stage/$module.profile.log" >&2; exit 1; }
    # Strict memory safety makes the compiler demand `unsafe` on every unsafe
    # construct, so a warning here is an unmarked one TARWIN-K0003 could not see.
    if grep -F 'StrictMemorySafety' "$stage/$module.profile.log" >/dev/null; then
        cat "$stage/$module.profile.log" >&2
        echo "$module ($target) has unsafe constructs not marked \`unsafe\`" >&2
        exit 1
    fi
    set --
    for file in "$sources"/*.swift; do set -- "$@" --source "$file"; done
    "$tool" --module "$module" --sil "$stage/$module.sil" "$@"

    case $target in
        aarch64-*) registers="-Xcc -mgeneral-regs-only" ;;
        x86_64-*) registers="-Xcc -mno-sse" ;;
        *) registers= ;;
    esac
    # shellcheck disable=SC2086
    embedded "$target" "$module" "$sources" -Osize -no-allocations $registers \
        -Xfrontend -disable-stack-protector \
        -emit-module -emit-module-path "$stage/$module.swiftmodule" \
        -c -o "$stage/$module.o" 2>"$stage/$module.object.log" \
        || { cat "$stage/$module.object.log" >&2; exit 1; }
    if llvm-objdump -h "$stage/$module.o" | grep -E '\.eh_frame|\.gcc_except_table' >/dev/null; then
        echo "$module ($target) was built with unwind tables" >&2
        exit 1
    fi
    llvm-objdump -d --no-show-raw-insn "$stage/$module.o" >"$stage/$module.disassembly"
    case $target in
        aarch64-*)
            awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' "$stage/$module.disassembly" \
                | sed 's/<[^>]*>//g' \
                | grep -E '(^|[[:space:],[{(])[vqdshbz][0-9]+([] ,.})]|$)' >"$stage/$module.fp" || true ;;
        x86_64-*)
            sed 's/<[^>]*>//g; s/%/ /g' "$stage/$module.disassembly" \
                | grep -E '(^|[[:space:],(])((xmm|ymm|zmm|mm)[0-9]+|st\([0-9]+\))' \
                >"$stage/$module.fp" || true ;;
        riscv64-*)
            sed 's/<[^>]*>//g' "$stage/$module.disassembly" \
                | grep -E '(^|[[:space:],(])[fv][0-9]+([] ,.)]|$)' >"$stage/$module.fp" || true ;;
        *) : >"$stage/$module.fp" ;;
    esac
    if [ -s "$stage/$module.fp" ]; then
        head -n 20 "$stage/$module.fp" >&2
        echo "$module ($target) uses floating-point or vector registers" >&2
        exit 1
    fi
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    mkdir "$out/$target"
    imported "$target" KCore "$root/kcore/Sources/KCore"
    imported "$target" TarwinMM "$root/tarwin-mm/Sources/TarwinMM"
    imported "$target" TarwinMMReclaim "$root/tarwin-mm/reclaim/Sources/TarwinMMReclaim"
    held "$target" TarwinMMVirt "$root/tarwin-mm/virt/Sources/TarwinMMVirt"
    echo "TarwinMMVirt kernel profile holds: $target"
    held "$target" TarwinMMVirtReclaim "$root/tarwin-mm/virt/Sources/TarwinMMVirtReclaim"
    echo "TarwinMMVirtReclaim kernel profile holds: $target"
done
