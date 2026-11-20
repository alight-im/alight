#!/bin/sh
# Compile the AES/XTS sector path for every kernel target without a heap.
set -eu
d=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
t=$(CDPATH='' cd -- "$d/../.." && pwd)
c=${SWIFTC:-swiftc}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  "$c" -enable-experimental-feature Embedded -O -wmo -target "$target" -parse-as-library \
    -no-allocations -emit-object -module-name XtsProfile \
    "$t/Sources/TRFS/Pager.swift" "$t/Sources/TRFS/XtsSector.swift" \
    "$t/Sources/TRFS/Aes256Xts.swift" "$d/XtsCipher.swift" \
    -o "$out/profile-$target.o"
  echo "$target: AES-256-XTS cipher and sector path compiled without allocations"
done
