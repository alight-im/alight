#!/bin/sh
# Compile the advanced synchronization primitives in the kernel's
# no-allocation Embedded Swift profile on every Tarwin target. TarwinSync is
# built as a dependency module first, exactly as the package composition uses
# it; TarwinSyncAdvanced itself is compiled with strict memory safety.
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
    shift 4
    nice -n 10 "$compiler" -target "$target" \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature Volatile \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -no-allocations -wmo -Osize -parse-as-library \
        -module-name "$module" -I "$stage" \
        -emit-module -emit-module-path "$stage/$module.swiftmodule" \
        -emit-object -o "$stage/$module.o" "$@" "$directory"/*.swift
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    stage=$out/$target
    mkdir "$stage"
    compile_one TarwinSync "$root/../Sources/TarwinSync" "$target" "$stage" \
        -strict-memory-safety
    compile_one TarwinSyncAdvanced "$root/Sources/TarwinSyncAdvanced" "$target" "$stage" \
        -strict-memory-safety
    echo "$target: TarwinSyncAdvanced compiles in no-allocation Embedded Swift"

    mkdir "$stage/order"
    nice -n 10 "$compiler" -target "$target" \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature Volatile \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -no-allocations -wmo -Osize -parse-as-library -D TARWIN_LOCK_ORDER \
        -strict-memory-safety \
        -module-name TarwinSync -I "$stage" \
        -emit-module -emit-module-path "$stage/order/TarwinSync.swiftmodule" \
        -emit-object -o "$stage/order/TarwinSync.o" "$root"/../Sources/TarwinSync/*.swift
    nice -n 10 "$compiler" -target "$target" \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature Volatile \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -no-allocations -wmo -Osize -parse-as-library -D TARWIN_LOCK_ORDER \
        -strict-memory-safety \
        -module-name TarwinSyncAdvanced -I "$stage/order" \
        -emit-module -emit-module-path "$stage/order/TarwinSyncAdvanced.swiftmodule" \
        -emit-object -o "$stage/order/TarwinSyncAdvanced.o" "$root"/Sources/TarwinSyncAdvanced/*.swift
    echo "$target: TarwinSyncAdvanced compiles with lock-order validation"
done
