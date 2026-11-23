#!/bin/sh
# Compile the path from a volume key object to a keyed cipher — the kernel
# keyring, TRFS, the CPU cipher and TRFSKeys, instantiated in a profile — for
# every kernel target without heap allocation. This is an object-only profile
# check; it boots nothing.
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
    tarwin-security/Sources/TarwinSecurity \
    trfs/Sources/TarwinFsWire trfs/Sources/TRFS trfs/Sources/TRFSCpuAes trfs/Sources/TRFSKeys; do
    name=${path##*/}
    "$compiler" "$@" -no-allocations -emit-module -module-name "$name" "$root/$path"/*.swift \
      -emit-module-path "$out/$target/$name.swiftmodule" -c -o "$out/$target/$name.o"
  done
  "$compiler" "$@" -no-allocations -emit-object -module-name KeysProfile \
    "$here/Profile.swift" -o "$out/$target/profile.o"
  echo "$target: volume keying compiled without allocations"
done
