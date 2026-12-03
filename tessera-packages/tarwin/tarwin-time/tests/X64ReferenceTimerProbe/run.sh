#!/bin/bash
# Run section 17.1's boot calibration of tarwin-time on a q35 machine: the
# reference timers come from the ACPI tables QEMU's firmware built, and the
# time-stamp counter is measured and corroborated against the event timer and
# the power-management timer. With KVM the measurement is also held to the
# host's own statement of its time-stamp counter where the host makes one.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
pkg=$(cd "$here/../.." && pwd)
bin=$(dirname "${EMBEDDED_SWIFTC:?Embedded Swift toolchain required}")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
triple=x86_64-unknown-none-elf
flags=(-target "$triple" -enable-experimental-feature Embedded -enable-experimental-feature Extern
  -enable-experimental-feature Volatile -enable-experimental-feature RawLayout
  -no-allocations -enable-builtin-module -Osize -wmo -parse-as-library -swift-version 6
  -Xfrontend -disable-stack-protector -I "$d")
"$bin/swiftc" "${flags[@]}" -module-name TarwinTime -emit-module \
  -emit-module-path "$d/TarwinTime.swiftmodule" "$pkg/Sources/TarwinTime"/*.swift
"$bin/clang" -target "$triple" -c "$here/Boot.S" -o "$d/Boot.o"
cat > "$d/layout" <<'LAYOUT'
ENTRY(_start)
PHDRS { text PT_LOAD FLAGS(5); data PT_LOAD FLAGS(6); note PT_NOTE FLAGS(4); }
SECTIONS {
  . = 0x100000;
  .note.Xen : { KEEP(*(.note.Xen)) } :text :note
  .text : { *(.text.boot) *(.text*) } :text
  .rodata : { *(.rodata*) } :text
  .data ALIGN(4096) : { *(.data*) } :data
  .bss (NOLOAD) : { *(.bss*) *(COMMON) } :data
}
LAYOUT

# build <name> [-D condition ...]
build() {
  local name=$1; shift
  "$bin/swiftc" "${flags[@]}" "$@" -emit-ir "$here/Probe.swift" \
    "$pkg/../tarboot/tests/FirmwareProbe/Memory.swift" -o "$d/$name.ll"
  "$bin/clang" -target "$triple" -Wno-override-module -ffunction-sections -fdata-sections -Oz \
    -c "$d/$name.ll" -o "$d/$name.o"
  "$bin/ld.lld" --gc-sections -T "$d/layout" "$d/Boot.o" "$d/$name.o" -o "$d/$name.elf"
}

# run <image> <qemu arguments...>: the image must exit with the pass value;
# isa-debug-exit makes the status ((value << 1) | 1).
run() {
  local image=$1 status=0; shift
  : > "$d/uart"
  timeout 120s qemu-system-x86_64 "$@" -smp 1 -m 128 -machine q35 -display none -nodefaults \
    -monitor none -no-reboot -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
    -serial "file:$d/uart" -kernel "$d/$image.elf" >"$d/log" 2>&1 || status=$?
  cat "$d/uart"
  if [[ $status != $(((0x10 << 1) | 1)) ]]; then
    cat "$d/log"
    echo "x64 reference timer probe ($image): exit status $status" >&2
    exit 1
  fi
  grep -Fxq 'X64-TWO-MEASUREMENTS-AGREE' "$d/uart"
  grep -Fxq 'X64-STATED-FREQUENCY-CORROBORATED' "$d/uart"
  grep -Fxq 'X64-WRONG-FREQUENCY-REFUSED' "$d/uart"
}

build both
build power -D NO_EVENT_TIMER
cpu=(-accel tcg -cpu qemu64)
if [[ -w /dev/kvm ]]; then cpu=(-accel kvm -cpu host); fi
run both "${cpu[@]}"
grep -Fxq 'X64-ACPI-EVENT-AND-POWER-TIMER' "$d/uart"
both=$(awk '/^X64-COUNTER-MEASURED/ { print $2, $3 }' "$d/uart")
run power "${cpu[@]}" -no-hpet
grep -Fxq 'X64-ACPI-POWER-TIMER-ONLY' "$d/uart"

# The host's own statement of the counter the guest reads unscaled.
if [[ -w /dev/kvm && -r /sys/devices/system/cpu/cpu0/tsc_freq_khz ]]; then
  khz=$(cat /sys/devices/system/cpu/cpu0/tsc_freq_khz)
  read -r hz uncertainty <<<"$both"
  off=$((hz > khz * 1000 ? hz - khz * 1000 : khz * 1000 - hz))
  if ((off > uncertainty + 1000)); then
    echo "x64 reference timer probe: measured $hz Hz, the host states $khz kHz" >&2
    exit 1
  fi
  echo "x64 reference timer probe: passed, measurement within the host's statement"
else
  echo "x64 reference timer probe: passed"
fi
