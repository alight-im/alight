#!/bin/sh
# Compile the synchronization objects in the kernel's no-allocation Embedded
# Swift profile on every Tarwin target. This catches host-only Swift standard
# library instantiations before they reach the kernel composition.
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
        -no-allocations -wmo -Osize -parse-as-library "$@" \
        -module-name "$module" -I "$stage" \
        -emit-module -emit-module-path "$stage/$module.swiftmodule" \
        -emit-object -o "$stage/$module.o" "$directory"/*.swift
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    stage=$out/$target
    mkdir "$stage"
    compile_one TarwinObject "$root/../tarwin-object/Sources/TarwinObject" "$target" "$stage"
    compile_one TarwinSync "$root/Sources/TarwinSync" "$target" "$stage"
    compile_one TarwinSyncObjects "$root/Sources/TarwinSyncObjects" "$target" "$stage"
    compile_one TarwinSyncAdvanced "$root/advanced/Sources/TarwinSyncAdvanced" "$target" "$stage"
    echo "$target: TarwinSync objects and advanced synchronization compile in no-allocation Embedded Swift"
    # The debug image's locks (section 15.1): validation changes the layout
    # and inlining contract of classed locks, so every downstream module in
    # this package must compile against the same flagged TarwinSync module.
    mkdir "$stage/order"
    compile_one TarwinObject "$root/../tarwin-object/Sources/TarwinObject" "$target" "$stage/order"
    compile_one TarwinSync "$root/Sources/TarwinSync" "$target" "$stage/order" -D TARWIN_LOCK_ORDER
    compile_one TarwinSyncObjects "$root/Sources/TarwinSyncObjects" "$target" "$stage/order" -D TARWIN_LOCK_ORDER
    compile_one TarwinSyncAdvanced "$root/advanced/Sources/TarwinSyncAdvanced" "$target" "$stage/order" -D TARWIN_LOCK_ORDER
    echo "$target: TarwinSync objects and advanced synchronization compile with lock-order validation"
done
