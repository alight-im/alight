#!/bin/sh
# Object-only Embedded Swift check for the Ember client core. It does not
# link or run anything.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
compiler=${SWIFTC:-swiftc}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  "$compiler" -target "$target" -wmo -Osize -parse-as-library \
    -enable-experimental-feature Embedded -no-allocations \
    -module-name Ember -emit-object "$here"/Sources/Ember/*.swift \
    -o "$out/ember-$target.o"
done
printf '%s\n' 'embedded objects: aarch64 x86_64 rv64'
