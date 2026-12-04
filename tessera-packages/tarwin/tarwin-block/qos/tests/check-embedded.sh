#!/bin/sh
# Compile the QoS enforcement module for every kernel target without heap
# allocation. Object-only profile check; it does not boot a kernel.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH='' cd -- "$here/../../.." && pwd)
compiler=${SWIFTC:-swiftc}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  mkdir "$out/$target"
  for dep in tarwin-ipc:TarwinIPC tarwin-device:TarwinIoCompletion tarwin-block:TarwinBlockWire tarwin-block:TarwinBlock; do
    name=${dep#*:}
    package=${dep%:*}
    "$compiler" -I "$out/$target" -target "$target" \
      -enable-experimental-feature Embedded -O -wmo -parse-as-library -emit-module \
      -module-name "$name" "$root/$package/Sources/$name"/*.swift \
      -emit-module-path "$out/$target/$name.swiftmodule"
  done
  "$compiler" -I "$out/$target" -target "$target" \
    -enable-experimental-feature Embedded -O -wmo -parse-as-library -emit-object \
    -no-allocations -module-name TarwinBlockQos \
    "$root/tarwin-block/qos/Sources/TarwinBlockQos"/*.swift \
    -o "$out/$target/qos.o"
  echo "$target: QoS enforcement compiled without allocations"
done
