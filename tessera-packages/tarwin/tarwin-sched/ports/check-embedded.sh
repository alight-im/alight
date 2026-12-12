#!/bin/sh
# Compile TarwinSchedPorts as the kernel compiles it: freestanding Embedded
# Swift with heap allocation disabled and strict memory safety, for every
# Tarwin target, each over its own architecture package, and hold the
# result to the kernel profile (TARWIN-K0001 contexts, TARWIN-K0003 unsafe
# invariants). The processor conformers and idle-entry lanes are kernel code
# only, so a hosted build does not compile them; this does.
# `check/Instance.swift` instantiates the generic kernel floating-point
# machine over fixed check types, each target's production floating-point
# lane, and each target's scheduler idle table and production idle lane. That
# is where forbidden allocation or a broken architecture conformance would be
# found. It does not link or boot.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
. "$root/tarwin-sched/swiftq.sh"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
compiler=${SWIFTC:-swiftc}

if [ -n "${TARWIN_KERNEL_CHECK_TOOL:-}" ]; then
    tool=$TARWIN_KERNEL_CHECK_TOOL
else
    scratch=${TARWIN_KERNEL_CHECK_SCRATCH:-$out/build}
    tarwin_sched_compile swift build -j 2 --package-path "$root/kcore" --scratch-path "$scratch" \
        --product tarwin-kernel-check >"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
    tool=$(tarwin_sched_compile swift build --package-path "$root/kcore" --scratch-path "$scratch" --show-bin-path)/tarwin-kernel-check
fi

compile_module() {
    module=$1
    path=$2
    shift 2
    tarwin_sched_compile "$compiler" \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module "$@" \
        -I "$dir" -module-name "$module" \
        -emit-module -emit-module-path "$dir/$module.swiftmodule" \
        -c "$root/$path"/*.swift -o "$dir/$module.o" 2>"$dir/$module.log" \
        || { cat "$dir/$module.log" >&2; echo "$module ($target) did not compile" >&2; exit 1; }
}

set --
for file in "$here"/Sources/TarwinSchedPorts/*.swift; do set -- "$@" --source "$file"; done

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    dir="$out/$target"
    mkdir "$dir"
    compile_module KCore kcore/Sources/KCore
    compile_module TarwinTime tarwin-time/Sources/TarwinTime
    compile_module TarwinSched tarwin-sched/Sources/TarwinSched
    case $target in
        aarch64-*)
            compile_module TarwinArchAarch64 tarwin-arch-aarch64/Sources/TarwinArchAarch64 ;;
        x86_64-*)
            compile_module TarwinArchX64 tarwin-arch-x64/Sources/TarwinArchX64 ;;
        riscv64-*)
            compile_module TarwinArchRv64 tarwin-arch-rv64/Sources/TarwinArchRv64 ;;
    esac
    compile_module TarwinSchedPorts tarwin-sched/ports/Sources/TarwinSchedPorts \
        -strict-memory-safety
    compile_module TarwinSchedPortsCheck tarwin-sched/ports/check \
        -strict-memory-safety
    for module in TarwinSchedPorts TarwinSchedPortsCheck; do
        if grep -F 'StrictMemorySafety' "$dir/$module.log" >/dev/null; then
            cat "$dir/$module.log" >&2
            echo "$module ($target) has unsafe constructs not marked \`unsafe\`" >&2
            exit 1
        fi
    done
    tarwin_sched_compile "$compiler" \
        -target "$target" -wmo -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module -strict-memory-safety \
        -I "$dir" -module-name TarwinSchedPorts \
        -emit-silgen -Xllvm -sil-print-debuginfo \
        "$here"/Sources/TarwinSchedPorts/*.swift -o "$dir/ports.sil" 2>"$dir/ports.sil.log" \
        || { cat "$dir/ports.sil.log" >&2; exit 1; }
    "$tool" --module TarwinSchedPorts --sil "$dir/ports.sil" "$@"
    case $target in
        aarch64-*)
            clang_target=aarch64-none-elf
            symbols="tarwin_sched_ports_fpsr_read tarwin_sched_ports_fpsr_write tarwin_sched_ports_paravirtual_read_barrier" ;;
        x86_64-*)
            clang_target=x86_64-none-elf
            symbols="tarwin_sched_ports_paravirtual_read_barrier" ;;
        riscv64-*)
            clang_target=riscv64-none-elf
            symbols="tarwin_sched_ports_paravirtual_read_barrier" ;;
    esac
    tarwin_sched_compile "${CLANG:-clang}" --target="$clang_target" -c \
        "$here/Sources/TarwinSchedPortsAsm/Status.S" -o "$dir/Status.o"
    for symbol in $symbols; do
        tarwin_sched_compile llvm-nm -g "$dir/Status.o" | grep -q " T $symbol\$" || {
            echo "Status.S does not define $symbol" >&2; exit 1; }
    done
    echo "Compiled TarwinSchedPorts: $target"
done
