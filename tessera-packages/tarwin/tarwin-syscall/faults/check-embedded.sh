#!/bin/sh
# Compile TarwinFaultJoin and the kernel modules it joins as freestanding
# Embedded Swift with heap allocation disabled, for every Tarwin target. A
# change that type-checks on the host but cannot enter the kernel image
# fails here. It does not link or boot a kernel. The join names the fault
# evidence of all three architecture ports in one module, so each target
# compiles every architecture module; the ports' own primitives activate
# only on their architecture, which is what makes the cross-architecture
# join representable.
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
    tarwin_syscall_swiftq "$compiler" \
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

for target in ${TARGETS:-aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi}; do
    dir="$out/$target"
    mkdir "$dir"
    compile_module KCore kcore/Sources/KCore
    compile_module TarwinObject tarwin-object/Sources/TarwinObject
    compile_module TarwinArchAarch64 tarwin-arch-aarch64/Sources/TarwinArchAarch64
    compile_module TarwinArchX64 tarwin-arch-x64/Sources/TarwinArchX64
    compile_module TarwinArchRv64 tarwin-arch-rv64/Sources/TarwinArchRv64
    compile_module TarwinMM tarwin-mm/Sources/TarwinMM
    compile_module TarwinMMVirt tarwin-mm/virt/Sources/TarwinMMVirt
    compile_module TarwinFaultJoin tarwin-syscall/faults/Sources/TarwinFaultJoin
    echo "Compiled TarwinFaultJoin: $target"
done
