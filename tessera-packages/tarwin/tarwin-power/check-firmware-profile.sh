#!/bin/sh
# Builds the devicetree idle-state, thermal-zone, thermal-cooling,
# operating-point, operating-point-dependency, clock, assigned-clock,
# basic-clock, GPIO-controlled-clock and basic-clock-rate resolution, interconnect, wake-source,
# power-domain, power-domain-performance, regulator, devicetree/fixed-ACPI system-power decoders, PCC channel/CPPC client machinery, terminal-handler chain projections, power-supply decoders and hardware-variant energy/frequency projections
# (Sources/TarwinPowerFirmware) as
# non-allocating Embedded Swift for the three ISAs, with
# profile/FirmwareProfile.swift instantiating them over a
# pinned blob so the specialized code is checked too.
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
      -enable-builtin-module -no-allocations -parse-as-library \
      -module-name "$name" -emit-module -emit-module-path "$out/$target/$name.swiftmodule" \
      -c "$@" -o "$out/$target/$name.o"
  }
  module KCore "$root"/kcore/Sources/KCore/*.swift
  module TarwinTime "$root"/tarwin-time/Sources/TarwinTime/*.swift
  module TarwinSched "$root"/tarwin-sched/Sources/TarwinSched/*.swift
  module TarwinBoot "$root"/tarwin-boot/Sources/TarwinBoot/*.swift
  module TarwinPower "$root"/tarwin-power/Sources/TarwinPower/*.swift
  module TarwinPowerFirmware "$root"/tarwin-power/Sources/TarwinPowerFirmware/*.swift
  module TarwinPowerFirmwareProfile "$here/profile/FirmwareProfile.swift"
  printf '%s\n' "$target: non-allocating embedded power firmware machinery built"
done
