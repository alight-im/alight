#!/bin/sh
# Builds the composition-facing power kernel log join as non-allocating
# Embedded Swift for the three ISAs, against the kernel log. It does not link
# or boot a kernel.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$here/../swiftq.sh"
root=$(CDPATH='' cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  mkdir "$out/$target"
  module() {
    tarwin_power_swiftq "${SWIFTC:-swiftc}" -I "$out/$target" -target "$target" -O -wmo \
      -enable-experimental-feature Embedded -enable-experimental-feature Extern \
      -enable-experimental-feature RawLayout -enable-experimental-feature Volatile \
      -enable-builtin-module -no-allocations -parse-as-library \
      -module-name "$1" -emit-module -emit-module-path "$out/$target/$1.swiftmodule" \
      -c "$root/$2"/*.swift -o "$out/$target/$1.o"
  }
  module KCore kcore/Sources/KCore
  module TarwinABI tarwin-syscall/Sources/TarwinABI
  module TarwinSyscall tarwin-syscall/Sources/TarwinSyscall
  module TarwinTime tarwin-time/Sources/TarwinTime
  module TarwinObject tarwin-object/Sources/TarwinObject
  module TarwinSched tarwin-sched/Sources/TarwinSched
  module TarwinIPC tarwin-ipc/Sources/TarwinIPC
  module TarwinIoCompletion tarwin-device/Sources/TarwinIoCompletion
  module TarwinDevice tarwin-device/Sources/TarwinDevice
  module TarwinTrace tarwin-trace/Sources/TarwinTrace
  module TarwinPower tarwin-power/Sources/TarwinPower
  module TarwinPowerDevices tarwin-power/Sources/TarwinPowerDevices
  module TarwinPowerLog tarwin-power/log/Sources/TarwinPowerLog
  module TarwinPowerKernelLog tarwin-power/kernel-log/Sources/TarwinPowerKernelLog
  printf '%s\n' "$target: non-allocating embedded power kernel log join built"
done
