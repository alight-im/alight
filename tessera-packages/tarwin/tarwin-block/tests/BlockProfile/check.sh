#!/bin/sh
# Compile the real block scheduler and completion-port binding for every
# kernel target without heap allocation. This is an object-only profile check;
# it does not boot a kernel or verify a device.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH='' cd -- "$here/../../.." && pwd)
compiler=${SWIFTC:-swiftc}
queue=${TARWIN_SWIFTQ:-$(command -v swiftq 2>/dev/null || true)}
if [ -z "$queue" ]; then
  echo "swiftq is required for Swift compile invocations" >&2
  exit 2
fi
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
for target in ${TARGETS:-aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi}; do
  mkdir "$out/$target"
  for dep in tarwin-ipc:TarwinIPC tarwin-device:TarwinIoCompletion tarwin-block:TarwinBlockWire; do
    name=${dep#*:}
    package=${dep%:*}
    "$queue" run "$compiler" -I "$out/$target" -target "$target" \
      -enable-experimental-feature Embedded \
      -enable-experimental-feature Extern \
      -enable-experimental-feature RawLayout \
      -enable-experimental-feature Volatile \
      -O -wmo -parse-as-library -emit-module \
      -module-name "$name" "$root/$package/Sources/$name"/*.swift \
      -emit-module-path "$out/$target/$name.swiftmodule"
  done
  "$queue" run "$compiler" -I "$out/$target" -target "$target" \
    -enable-experimental-feature Embedded \
    -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout \
    -enable-experimental-feature Volatile \
    -O -wmo -parse-as-library -emit-object \
    -no-allocations -module-name TarwinBlock "$root/tarwin-block/Sources/TarwinBlock"/*.swift \
    -o "$out/$target/block.o"
  echo "$target: block scheduler compiled without allocations"
done
