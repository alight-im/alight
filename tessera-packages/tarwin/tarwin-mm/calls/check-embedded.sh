#!/bin/sh
# Compile TarwinMM, TarwinMMCalls and TarwinMMChannelTransfers, with the
# modules they import, as
# freestanding Embedded Swift with heap allocation disabled, for every Tarwin
# target. TarwinMM is compiled with kcore alone before it (Tarwin section
# 36.1, layer 1): a source in it that reaches for the object or call layer
# fails here. It does not link or boot a kernel.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-swiftc}

compile_module() {
    module=$1
    path=$2
    nice -n 10 "$compiler" \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -I "$dir" -module-name "$module" \
        -emit-module -emit-module-path "$dir/$module.swiftmodule" \
        -c "$root/$path"/*.swift -o "$dir/$module.o"
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    dir="$out/$target"
    mkdir "$dir"
    compile_module KCore kcore/Sources/KCore
    compile_module TarwinMM tarwin-mm/Sources/TarwinMM
    compile_module TarwinABI tarwin-syscall/Sources/TarwinABI
    compile_module TarwinSyscall tarwin-syscall/Sources/TarwinSyscall
    compile_module TarwinObject tarwin-object/Sources/TarwinObject
    compile_module TarwinMMCalls tarwin-mm/calls/Sources/TarwinMMCalls
    compile_module TarwinTime tarwin-time/Sources/TarwinTime
    compile_module TarwinSched tarwin-sched/Sources/TarwinSched
    compile_module TarwinIPC tarwin-ipc/Sources/TarwinIPC
    compile_module TarwinIPCChannels tarwin-ipc/Sources/TarwinIPCChannels
    compile_module TarwinMMChannelTransfers tarwin-mm/calls/Sources/TarwinMMChannelTransfers
    echo "Compiled TarwinMM, TarwinMMCalls and TarwinMMChannelTransfers: $target"
done
