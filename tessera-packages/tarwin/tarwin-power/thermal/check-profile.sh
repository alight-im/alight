#!/bin/sh
# Builds thermal-pressure propagation as non-allocating Embedded Swift for
# the three ISAs. It does not link or boot a kernel.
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
      -enable-experimental-feature Embedded -enable-experimental-feature RawLayout \
      -no-allocations -parse-as-library \
      -module-name "$1" -emit-module -emit-module-path "$out/$target/$1.swiftmodule" \
      -c "$root/$2"/*.swift -o "$out/$target/$1.o"
  }
  module TarwinTime tarwin-time/Sources/TarwinTime
  module TarwinSched tarwin-sched/Sources/TarwinSched
  module TarwinPower tarwin-power/Sources/TarwinPower
  module TarwinThermal tarwin-power/thermal/Sources/TarwinThermal
  printf '%s\n' "$target: non-allocating embedded thermal propagation built"
done
