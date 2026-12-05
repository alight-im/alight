#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$here/swiftq.sh"
src="$here/Sources/TarwinPower"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  mkdir "$out/$target"
  tarwin_power_swiftq "${SWIFTC:-swiftc}" -target "$target" -O -wmo -enable-experimental-feature Embedded \
    -no-allocations -parse-as-library -emit-module -module-name TarwinTime \
    "$here/../tarwin-time/Sources/TarwinTime"/*.swift \
    -emit-module-path "$out/$target/TarwinTime.swiftmodule"
  tarwin_power_swiftq "${SWIFTC:-swiftc}" -I "$out/$target" -target "$target" -O -wmo \
    -enable-experimental-feature Embedded -enable-experimental-feature RawLayout \
    -no-allocations -parse-as-library -emit-module \
    -module-name TarwinSched "$here/../tarwin-sched/Sources/TarwinSched"/*.swift \
    -emit-module-path "$out/$target/TarwinSched.swiftmodule"
  tarwin_power_swiftq "${SWIFTC:-swiftc}" -I "$out/$target" -target "$target" -O -wmo \
    -enable-experimental-feature Embedded -no-allocations -parse-as-library -emit-object \
    -module-name TarwinPower "$src"/*.swift -o "$out/$target/power.o"
  tarwin_power_swiftq "${SWIFTC:-swiftc}" -target "$target" -O -wmo -enable-experimental-feature Embedded \
    -no-allocations -parse-as-library -emit-object -module-name TarwinEnergy \
    "$src/Accounting.swift" "$src/EnergyLedger.swift" "$src/EnergyRunBook.swift" -o "$out/$target/energy.o"
  tarwin_power_swiftq "${SWIFTC:-swiftc}" -target "$target" -O -wmo -enable-experimental-feature Embedded \
    -no-allocations -parse-as-library -emit-object -module-name TarwinWake \
    "$src/WakeGate.swift" "$src/Wake.swift" "$src/WakeSources.swift" "$src/WakeAlarms.swift" -o "$out/$target/wake.o"
  printf '%s\n' "$target: non-allocating embedded power object and focused energy/wake objects built"
done
