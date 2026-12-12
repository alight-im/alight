#!/bin/sh
# Builds the ACPI idle-state/resource-dependency, processor-error-polling, thermal-zone, performance-state and Time and Alarm decoders (Sources/TarwinPowerACPI)
# as Embedded Swift for the three ISAs, with profile/AcpiProfile.swift
# instantiating them over a concrete host so the specialized code is lowered
# too. Firmware interpretation is cold boot work and allocates, as
# tarwin-device's TarwinFirmware does; everything under it stays non-allocating.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$here/swiftq.sh"
root=$(CDPATH='' cd -- "$here/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  mkdir "$out/$target"
  module() {
    name=$1
    shift
    tarwin_power_swiftq "${SWIFTC:-swiftc}" -I "$out/$target" -target "$target" -O -wmo \
      -enable-experimental-feature Embedded -enable-experimental-feature Extern \
      -enable-experimental-feature RawLayout -enable-experimental-feature Volatile \
      -enable-builtin-module -parse-as-library \
      -module-name "$name" -emit-module -emit-module-path "$out/$target/$name.swiftmodule" \
      -c "$@" -o "$out/$target/$name.o"
  }
  module KCore -no-allocations "$root"/kcore/Sources/KCore/*.swift
  module TarwinTime -no-allocations "$root"/tarwin-time/Sources/TarwinTime/*.swift
  module TarwinSched -no-allocations "$root"/tarwin-sched/Sources/TarwinSched/*.swift
  module TarwinBoot -no-allocations "$root"/tarwin-boot/Sources/TarwinBoot/*.swift
  module TarwinPower -no-allocations "$root"/tarwin-power/Sources/TarwinPower/*.swift
  module TarwinIPC "$root"/tarwin-ipc/Sources/TarwinIPC/*.swift
  module TarwinIoCompletion "$root"/tarwin-device/Sources/TarwinIoCompletion/*.swift
  module TarwinObject "$root"/tarwin-object/Sources/TarwinObject/*.swift
  module TarwinABI "$root"/tarwin-syscall/Sources/TarwinABI/*.swift
  module TarwinSyscall "$root"/tarwin-syscall/Sources/TarwinSyscall/*.swift
  module TarwinIO "$root"/tarwin-device/Sources/TarwinDevice/*.swift
  module TarwinFirmware -module-alias TarwinDevice=TarwinIO \
    "$root"/tarwin-device/Sources/TarwinFirmware/*.swift
  module TarwinPowerACPI "$root"/tarwin-power/Sources/TarwinPowerACPI/*.swift
  module TarwinPowerACPIProfile "$here/profile/AcpiProfile.swift"
  printf '%s\n' "$target: embedded ACPI power decoders built"
done
