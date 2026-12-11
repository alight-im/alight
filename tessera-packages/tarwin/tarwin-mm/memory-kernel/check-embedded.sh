#!/bin/sh
# Compile TarwinMemoryKernel and the kernel modules it joins as freestanding
# Embedded Swift with heap allocation disabled, for every Tarwin target, and
# hold TarwinMemoryKernel itself to Tarwin section 8.1's kernel profile:
# TARWIN-K0001 context discipline, TARWIN-K0002 recursion, TARWIN-K0003 unsafe
# invariants, the floating-point/vector object rule and the unwind-table rule.
# The imported modules are compiled as the kernel compiles them; their own
# packages hold them to the profile. A change that type-checks on the host
# but cannot enter the kernel image fails here. It does not link or boot a
# kernel.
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

# A module TarwinMemoryKernel imports, emitted in dependency order; the
# profile of each one is its own package's obligation.
imported() { # target, module, source folder
    target=$1 module=$2 sources=$3
    embedded "$target" "$module" "$sources" -O -no-allocations \
        -emit-module -emit-module-path "$out/$target/$module.swiftmodule" \
        -c -o "$out/$target/$module.o" 2>"$out/$target/$module.log" \
        || { cat "$out/$target/$module.log" >&2; exit 1; }
}

# TarwinMemoryKernel itself: strict memory safety, the context/recursion/
# unsafe checker, no unwind tables, and no floating-point or vector register
# in the machine code.
held() {
    target=$1 module=TarwinMemoryKernel sources=$root/tarwin-mm/memory-kernel/Sources/TarwinMemoryKernel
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
    imported "$target" TarwinABI "$root/tarwin-syscall/Sources/TarwinABI"
    imported "$target" TarwinSyscall "$root/tarwin-syscall/Sources/TarwinSyscall"
    imported "$target" KCore "$root/kcore/Sources/KCore"
    imported "$target" TarwinSecurity "$root/tarwin-security/Sources/TarwinSecurity"
    imported "$target" TarwinSecurityKernel "$root/tarwin-security/security-kernel/Sources/TarwinSecurityKernel"
    imported "$target" TarwinTime "$root/tarwin-time/Sources/TarwinTime"
    imported "$target" TarwinObject "$root/tarwin-object/Sources/TarwinObject"
    imported "$target" TarwinSync "$root/tarwin-sync/Sources/TarwinSync"
    imported "$target" TarwinSched "$root/tarwin-sched/Sources/TarwinSched"
    imported "$target" TarwinBoot "$root/tarwin-boot/Sources/TarwinBoot"
    imported "$target" TarwinIPC "$root/tarwin-ipc/Sources/TarwinIPC"
    imported "$target" TarwinIoCompletion "$root/tarwin-device/Sources/TarwinIoCompletion"
    imported "$target" TarwinObjectCalls "$root/tarwin-syscall/providers/Sources/TarwinObjectCalls"
    imported "$target" TarwinSyncCalls "$root/tarwin-syscall/providers/Sources/TarwinSyncCalls"
    imported "$target" TarwinKernelCalls "$root/tarwin-syscall/providers/Sources/TarwinKernelCalls"
    imported "$target" TarwinCallKernel "$root/tarwin-syscall/providers/Sources/TarwinCallKernel"
    imported "$target" TarwinMM "$root/tarwin-mm/Sources/TarwinMM"
    imported "$target" TarwinMMVirt "$root/tarwin-mm/virt/Sources/TarwinMMVirt"
    imported "$target" TarwinMMReclaim "$root/tarwin-mm/reclaim/Sources/TarwinMMReclaim"
    imported "$target" TarwinMMVirtReclaim "$root/tarwin-mm/virt/Sources/TarwinMMVirtReclaim"
    imported "$target" TarwinMMCalls "$root/tarwin-mm/calls/Sources/TarwinMMCalls"
    held "$target"
    echo "TarwinMemoryKernel kernel profile holds: $target"
done
