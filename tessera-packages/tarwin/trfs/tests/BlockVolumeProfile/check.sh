#!/bin/sh
# Compile the kernel volume's block path — volume, XTS, channel, scheduler and
# ring, instantiated with a concrete link — for every kernel target without
# heap allocation. This is an object-only profile check; it boots nothing.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH='' cd -- "$here/../../.." && pwd)
compiler=${SWIFTC:-swiftc}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  mkdir "$out/$target"
  set -- -I "$out/$target" -target "$target" -O -wmo -parse-as-library \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-experimental-feature Volatile \
    -enable-builtin-module
  for path in tarwin-syscall/Sources/TarwinABI tarwin-syscall/Sources/TarwinSyscall \
    kcore/Sources/KCore tarwin-object/Sources/TarwinObject tarwin-mm/Sources/TarwinMM \
    tarwin-ipc/Sources/TarwinIPC tarwin-device/Sources/TarwinIoCompletion \
    tarwin-block/Sources/TarwinBlockWire tarwin-block/Sources/TarwinBlock \
    tarwin-block/qos/Sources/TarwinBlockQos \
    trfs/Sources/TarwinFsWire trfs/Sources/TRFS trfs/Sources/TRFSBlock; do
    name=${path##*/}
    "$compiler" "$@" -no-allocations -emit-module -module-name "$name" "$root/$path"/*.swift \
      -emit-module-path "$out/$target/$name.swiftmodule" -c -o "$out/$target/$name.o"
  done
  "$compiler" "$@" -no-allocations -emit-object -module-name BlockVolumeProfile \
    "$here/Profile.swift" -o "$out/$target/profile.o"
  echo "$target: TRFS volume block path compiled without allocations"
done
