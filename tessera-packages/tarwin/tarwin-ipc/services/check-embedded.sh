#!/bin/sh
# Compile TarwinIPCServices and the modules it joins as freestanding Embedded
# Swift with heap allocation disabled, for every Tarwin target. A change that
# type-checks on the host but cannot enter the kernel image fails here. It
# does not link or boot a kernel.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../swiftq.sh"
compiler=${SWIFTC:-swiftc}

compile_module() {
    module=$1
    path=$2
    tarwin_ipc_swiftq "$compiler" \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-experimental-feature Volatile \
        -enable-builtin-module \
        -I "$dir" -module-name "$module" \
        -emit-module -emit-module-path "$dir/$module.swiftmodule" \
        -c "$root/$path"/*.swift -o "$dir/$module.o"
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    dir="$out/$target"
    mkdir "$dir"
    compile_module TarwinABI tarwin-syscall/Sources/TarwinABI
    compile_module TarwinTime tarwin-time/Sources/TarwinTime
    compile_module TarwinObject tarwin-object/Sources/TarwinObject
    compile_module TarwinIPC tarwin-ipc/Sources/TarwinIPC
    compile_module TarwinSched tarwin-sched/Sources/TarwinSched
    compile_module TarwinIPCChannels tarwin-ipc/Sources/TarwinIPCChannels
    compile_module TarwinIPCServices tarwin-ipc/services/Sources/TarwinIPCServices
    echo "Compiled TarwinIPCServices: $target"
done
