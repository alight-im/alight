#!/bin/sh
# Compile TarwinSchedKernel as the kernel compiles it: freestanding Embedded
# Swift with heap allocation disabled and strict memory safety, for every
# Tarwin target, and hold it to the kernel profile (TARWIN-K0001 contexts,
# TARWIN-K0003 unsafe invariants). The scheduler is generic over its
# platform, so `check/Instance.swift` is compiled too: it instantiates every
# operation, which is where the compiler would find an allocation. It does
# not link or boot.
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
        -enable-experimental-feature SuppressedAssociatedTypes \
        -enable-builtin-module "$@" \
        -I "$dir" -module-name "$module" \
        -emit-module -emit-module-path "$dir/$module.swiftmodule" \
        -c "$root/$path"/*.swift -o "$dir/$module.o" 2>"$dir/$module.log" \
        || { cat "$dir/$module.log" >&2; echo "$module ($target) did not compile" >&2; exit 1; }
}

set --
for file in "$here"/Sources/TarwinSchedKernel/*.swift; do set -- "$@" --source "$file"; done

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    dir="$out/$target"
    mkdir "$dir"
    compile_module KCore kcore/Sources/KCore
    compile_module TarwinTime tarwin-time/Sources/TarwinTime
    compile_module TarwinTimeDeep tarwin-time/deep/Sources/TarwinTimeDeep
    compile_module TarwinSched tarwin-sched/Sources/TarwinSched
    compile_module TarwinSchedEnergy tarwin-sched/energy/Sources/TarwinSchedEnergy \
        -strict-memory-safety
    compile_module TarwinSchedKernel tarwin-sched/sched-kernel/Sources/TarwinSchedKernel \
        -strict-memory-safety
    compile_module TarwinSchedKernelCheck tarwin-sched/sched-kernel/check -strict-memory-safety
    for module in TarwinSchedEnergy TarwinSchedKernel TarwinSchedKernelCheck; do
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
        -enable-experimental-feature SuppressedAssociatedTypes \
        -enable-builtin-module -strict-memory-safety \
        -I "$dir" -module-name TarwinSchedKernel \
        -emit-silgen -Xllvm -sil-print-debuginfo \
        "$here"/Sources/TarwinSchedKernel/*.swift -o "$dir/kernel.sil" 2>"$dir/kernel.sil.log" \
        || { cat "$dir/kernel.sil.log" >&2; exit 1; }
    "$tool" --module TarwinSchedKernel --sil "$dir/kernel.sil" "$@"
    echo "Compiled TarwinSchedKernel: $target"
done
