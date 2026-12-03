#!/bin/bash
# Run the x64 deadline-timer path of tarwin-time on a real local APIC in
# TSC-deadline mode (section 17.2 rule 3) with the boot CPU's run queue.
#
# QEMU's emulated CPUs have no TSC-deadline timer, so the positive run needs
# KVM. Without it only the refusal run executes and the script says so and
# exits 77.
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
for src in "$pkg/Sources/TarwinTime" "$pkg/../tarwin-sched/Sources/TarwinSched" \
  "$pkg/../../tessera/build/tarwin/Sources/TarwinBootstrap"; do
  name=$(basename "$src")
  "$bin/swiftc" "${flags[@]}" -module-name "$name" -emit-module \
    -emit-module-path "$d/$name.swiftmodule" "$src"/*.swift
done
swift "$here/Boot.swift" > "$d/Boot.S"
"$bin/clang" -target "$triple" -c "$d/Boot.S" -o "$d/Boot.o"
swift "$pkg/tools/X64Timer.swift" > "$d/X64Timer.ll"
"$bin/clang" -target "$triple" -Wno-override-module -Oz -c "$d/X64Timer.ll" -o "$d/X64Timer.o"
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
  "$bin/swiftc" "${flags[@]}" "$@" -emit-ir "$here/Probe.swift" "$here/../DeadlineDispatch.swift" \
    "$here/../X64CounterRate.swift" \
    "$pkg/../tarboot/tests/FirmwareProbe/Memory.swift" -o "$d/$name.ll"
  "$bin/clang" -target "$triple" -Wno-override-module -ffunction-sections -fdata-sections -Oz -c "$d/$name.ll" -o "$d/$name.o"
  "$bin/ld.lld" --gc-sections -T "$d/layout" "$d/Boot.o" "$d/X64Timer.o" "$d/$name.o" -o "$d/$name.elf"
}

# boot <image> <qemu cpu arguments...> leaves QEMU's exit status in $status;
# isa-debug-exit makes it ((value << 1) | 1).
boot() {
  local image=$1; shift
  status=0
  : > "$d/uart"
  timeout 60s qemu-system-x86_64 "$@" -smp 1 -m 128 -machine q35 -display none -nodefaults \
    -monitor none -no-reboot -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
    -serial "file:$d/uart" -kernel "$d/$image.elf" >"$d/log" 2>&1 || status=$?
}

# run <image> <expected exit status> <qemu cpu arguments...>
run() {
  local image=$1 expected=$2; shift 2
  boot "$image" "$@"
  if [[ $status != "$expected" ]]; then
    cat "$d/log" "$d/uart"
    echo "x64 deadline probe ($image): exit status $status, expected $expected" >&2
    exit 1
  fi
}

build strict
# An emulated CPU without the TSC-deadline timer: nothing is programmed.
run strict $(((0x26 << 1) | 1)) -accel tcg -cpu qemu64
grep -Fx 'X64-NO-TSC-DEADLINE-REFUSED' "$d/uart"

if [[ ! -w /dev/kvm ]]; then
  echo "x64 deadline probe: no KVM, the TSC-deadline run was not executed" >&2
  exit 77
fi

# A host that is itself a virtual machine may hide the invariant-TSC bit, in
# which case KVM cannot offer it. The strict image must then refuse, and the
# deadline path runs in the image that relies on the corroborated rate alone:
# one CPU that never sleeps, with the rate checked against the power-
# management timer before and after.
image=strict
cpu=(-accel kvm -cpu host,invtsc=on,tsc-deadline=on,x2apic=on)
if ! qemu-system-x86_64 "${cpu[@]}" -machine none -display none -nodefaults -S \
  -monitor none -pidfile "$d/pid" -daemonize >"$d/log" 2>&1; then
  cpu=(-accel kvm -cpu host,tsc-deadline=on,x2apic=on)
  run strict $(((0x27 << 1) | 1)) "${cpu[@]}"
  grep -Fx 'X64-NO-INVARIANT-TSC-REFUSED' "$d/uart"
  image=corroborated
  build corroborated -D CORROBORATED_TSC
else
  kill "$(cat "$d/pid")"
fi
# A CPU without the crystal ratio of CPUID leaf 15H reports no rate through
# KVM unless the machine is given one: the hypervisor timing leaf is published
# only for an explicit rate. The host's own rate keeps the guest TSC unscaled,
# and a wrong guess cannot pass, because the probe corroborates the rate
# against the power-management timer.
boot "$image" "${cpu[@]}"
if [[ $status == $(((0x28 << 1) | 1)) ]]; then
  grep -Fx 'X64-NO-TSC-FREQUENCY-REFUSED' "$d/uart"
  if [[ -r /sys/devices/system/cpu/cpu0/tsc_freq_khz ]]; then
    khz=$(cat /sys/devices/system/cpu/cpu0/tsc_freq_khz)
  else
    khz=$(awk '/^cpu MHz/ { printf "%d", $4 * 1000; exit }' /proc/cpuinfo)
  fi
  cpu[3]+=",tsc-frequency=$((khz * 1000))"
fi

run "$image" 33 "${cpu[@]}"
grep -Fx 'X64-TSC-DEADLINE-LVT-SLICE-AND-TICKLESS-IDLE' "$d/uart"
grep -Fx 'X64-TWO-TIMERS-ONE-IRQ' "$d/uart"

# The same machine with twice the reported rate fails calibration and never
# reaches the timer.
flag=()
if [[ $image == corroborated ]]; then flag=(-D CORROBORATED_TSC); fi
build wrong "${flag[@]}" -D WRONG_RATE
run wrong $(((0x29 << 1) | 1)) "${cpu[@]}"
grep -Fx 'X64-WRONG-TSC-RATE-REFUSED' "$d/uart"
echo "x64 deadline probe: passed ($image TSC)"
