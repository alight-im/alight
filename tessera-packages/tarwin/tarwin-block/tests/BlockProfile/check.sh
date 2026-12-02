#!/bin/sh
# Compile the real block scheduler and completion-port binding for every
# kernel target without heap allocation. This is an object-only profile check;
# it does not boot a kernel or verify a device.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH='' cd -- "$here/../../.." && pwd)
compiler=${SWIFTC:-swiftc}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  mkdir "$out/$target"
  for dep in tarwin-ipc:TarwinIPC tarwin-device:TarwinIoCompletion tarwin-block:TarwinBlockWire; do
    name=${dep#*:}
    package=${dep%:*}
    "$compiler" -I "$out/$target" -target "$target" \
      -enable-experimental-feature Embedded -O -wmo -parse-as-library -emit-module \
      -module-name "$name" "$root/$package/Sources/$name"/*.swift \
      -emit-module-path "$out/$target/$name.swiftmodule"
  done
  "$compiler" -I "$out/$target" -target "$target" \
    -enable-experimental-feature Embedded -O -wmo -parse-as-library -emit-object \
    -no-allocations -module-name TarwinBlock "$root/tarwin-block/Sources/TarwinBlock"/*.swift \
    -o "$out/$target/block.o"
  echo "$target: block scheduler compiled without allocations"
done
