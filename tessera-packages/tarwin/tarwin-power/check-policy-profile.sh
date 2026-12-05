#!/bin/sh
# Builds the Power resource's policy (Sources/TarwinPowerPolicy) as
# non-allocating Embedded Swift for the three ISAs, against the object
# model's resource directory and the IPC layer's ring-polling directory.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$here/swiftq.sh"
root=$(CDPATH='' cd -- "$here/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  mkdir "$out/$target"
  module() {
    tarwin_power_swiftq "${SWIFTC:-swiftc}" -I "$out/$target" -target "$target" -O -wmo \
      -enable-experimental-feature Embedded -enable-experimental-feature RawLayout \
      -no-allocations -parse-as-library \
      -module-name "$1" -emit-module -emit-module-path "$out/$target/$1.swiftmodule" \
      -c "$root/$2"/*.swift -o "$out/$target/$1.o"
  }
  module TarwinABI tarwin-syscall/Sources/TarwinABI
  module TarwinSyscall tarwin-syscall/Sources/TarwinSyscall
  module TarwinTime tarwin-time/Sources/TarwinTime
  module TarwinObject tarwin-object/Sources/TarwinObject
  module TarwinSched tarwin-sched/Sources/TarwinSched
  module TarwinIPC tarwin-ipc/Sources/TarwinIPC
  module TarwinIPCChannels tarwin-ipc/Sources/TarwinIPCChannels
  module TarwinIPCObservers tarwin-ipc/Sources/TarwinIPCObservers
  module TarwinPower tarwin-power/Sources/TarwinPower
  module TarwinPowerPolicy tarwin-power/Sources/TarwinPowerPolicy
  printf '%s\n' "$target: non-allocating embedded Power resource policy built"
done
