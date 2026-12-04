#!/bin/sh
# Compile the syscall provider modules in the kernel's no-allocation Embedded
# Swift profile on every Tarwin target. This catches host-runtime allocation
# and host-only standard-library use before the providers reach kernel
# composition. It does not link or boot a kernel.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tarwin=$(CDPATH= cd -- "$root/../.." && pwd)
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../swiftq.sh"
compiler=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

compile_one() {
    module=$1
    directory=$2
    target=$3
    stage=$4
    tarwin_syscall_swiftq "$compiler" -target "$target" \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -no-allocations -wmo -Osize -parse-as-library \
        -module-name "$module" -I "$stage" \
        -emit-module -emit-module-path "$stage/$module.swiftmodule" \
        -emit-object -o "$stage/$module.o" "$tarwin/$directory"/*.swift
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    stage=$out/$target
    mkdir "$stage"
    compile_one TarwinABI tarwin-syscall/Sources/TarwinABI "$target" "$stage"
    compile_one TarwinSyscall tarwin-syscall/Sources/TarwinSyscall "$target" "$stage"
    compile_one KCore kcore/Sources/KCore "$target" "$stage"
    compile_one TarwinObject tarwin-object/Sources/TarwinObject "$target" "$stage"
    compile_one TarwinSync tarwin-sync/Sources/TarwinSync "$target" "$stage"
    compile_one TarwinObjectCalls tarwin-syscall/providers/Sources/TarwinObjectCalls "$target" "$stage"
    compile_one TarwinSyncCalls tarwin-syscall/providers/Sources/TarwinSyncCalls "$target" "$stage"
    compile_one TarwinKernelCalls tarwin-syscall/providers/Sources/TarwinKernelCalls "$target" "$stage"
    echo "$target: Tarwin syscall providers compile in no-allocation Embedded Swift"
done
