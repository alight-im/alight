#!/bin/sh
# Compile the panic, watchdog and recovery subsystem in the kernel's
# no-allocation Embedded Swift profile on every Tarwin target. The panic path
# in particular must never reach the allocator; hosted tests cannot show that.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
compiler=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

compile_one() {
    module=$1
    directory=$2
    target=$3
    stage=$4
    nice -n 10 "$compiler" -target "$target" \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -no-allocations -wmo -Osize -parse-as-library \
        -module-name "$module" -I "$stage" \
        -emit-module -emit-module-path "$stage/$module.swiftmodule" \
        -emit-object -o "$stage/$module.o" "$directory"/*.swift
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    stage=$out/$target
    mkdir "$stage"
    compile_one KCore "$root/../kcore/Sources/KCore" "$target" "$stage"
    compile_one TarwinPanic "$root/Sources/TarwinPanic" "$target" "$stage"
    echo "$target: TarwinPanic compiles in no-allocation Embedded Swift"
done
