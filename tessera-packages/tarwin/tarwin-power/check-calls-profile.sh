#!/bin/sh
# Builds the power system-call bridge (Sources/TarwinPowerCalls) as
# non-allocating Embedded Swift for the three ISAs, against the system-call
# layer's power provider.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$here/swiftq.sh"
syscall="$here/../tarwin-syscall"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  mkdir "$out/$target"
  module() {
    name=$1
    shift
    tarwin_power_swiftq "${SWIFTC:-swiftc}" -I "$out/$target" -target "$target" -O -wmo \
      -enable-experimental-feature Embedded -enable-experimental-feature RawLayout \
      -no-allocations -parse-as-library -emit-module \
      -module-name "$name" "$@" -emit-module-path "$out/$target/$name.swiftmodule"
  }
  module TarwinTime "$here/../tarwin-time/Sources/TarwinTime"/*.swift
  module TarwinSched "$here/../tarwin-sched/Sources/TarwinSched"/*.swift
  module TarwinPower "$here/Sources/TarwinPower"/*.swift
  module TarwinABI "$syscall/Sources/TarwinABI"/*.swift
  module TarwinSyscall "$syscall/Sources/TarwinSyscall"/*.swift
  module TarwinKernelCalls "$syscall/providers/Sources/TarwinKernelCalls/PowerCalls.swift"
  tarwin_power_swiftq "${SWIFTC:-swiftc}" -I "$out/$target" -target "$target" -O -wmo \
    -enable-experimental-feature Embedded -no-allocations -parse-as-library -emit-object \
    -module-name TarwinPowerCalls "$here/Sources/TarwinPowerCalls"/*.swift \
    -o "$out/$target/power-calls.o"
  printf '%s\n' "$target: non-allocating embedded power call bridge built"
done
