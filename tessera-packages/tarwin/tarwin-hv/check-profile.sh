#!/bin/sh
# The kernel-profile gate of this package (decision HV-027): TarwinHVNested,
# TarwinHV and TarwinHVCalls compile as whole allocation-free Embedded Swift
# modules for aarch64, x64 and rv64, with the flags and module order of the
# kernel image build. Compiles this package only; the image build links it.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
compiler=${SWIFTC:-swiftc}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  mkdir -p "$out/$target"
  for source in tarwin-syscall/Sources/TarwinABI tarwin-syscall/Sources/TarwinSyscall \
    kcore/Sources/KCore tarwin-mm/Sources/TarwinMM tarwin-object/Sources/TarwinObject \
    tarwin-hv/nested/Sources/TarwinHVNested \
    tarwin-hv/Sources/TarwinHV tarwin-hv/Sources/TarwinHVCalls; do
    module=${source##*/}
    nice -n 10 "$compiler" -target "$target" -wmo -O -no-allocations -parse-as-library \
      -enable-experimental-feature Embedded -enable-experimental-feature Extern \
      -enable-experimental-feature RawLayout -enable-experimental-feature Volatile \
      -enable-builtin-module -I "$out/$target" -module-name "$module" -emit-module \
      -emit-module-path "$out/$target/$module.swiftmodule" -c "$here/../$source"/*.swift \
      -o "$out/$target/$module.o"
  done
  echo "tarwin-hv kernel profile: $target passes"
done
