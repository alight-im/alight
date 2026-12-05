#!/bin/sh
# Compile the crash-consistency substrate as freestanding Embedded Swift with
# heap allocation disabled for every Tarwin target. This is an object/typecheck
# gate, not a linked or booted kernel.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-swiftc}

for target in ${TARGETS:-aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi}; do
    dir="$out/$target"
    mkdir "$dir"
    nice -n 10 "$compiler" \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
        -strict-memory-safety -warnings-as-errors \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module \
        -module-name TRFSJournal \
        -emit-module -emit-module-path "$dir/TRFSJournal.swiftmodule" \
        -c "$root/Sources/TRFSJournal"/*.swift -o "$dir/TRFSJournal.o"
    echo "Compiled TRFSJournal: $target"
done
