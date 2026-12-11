#!/bin/sh
# Execute Tarwin's x64 hard-lockup performance-counter source and profiling
# overflow router on QEMU. The measured path is the production counter choice,
# MSR programming and shared performance-interrupt service: ordinary
# interrupts stay masked while watchdog and sampling overflows arrive as NMIs,
# the watchdog is claimed first, the profiling counter is restarted with
# interrupted frame-pointer evidence and the route reopens the local-APIC
# performance entry once. Hardware virtualization with the host PMU is
# the positive execution target; a processor model without a usable counter
# or x2APIC reports NOT RUN rather than failing. X64_QEMU names the emulator
# and EMBEDDED_SWIFTC (or SWIFTC) the swift.org compiler whose freestanding
# Embedded library Xcode does not carry.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 hard-lockup NMI: NOT RUN, $qemu is not installed"
  exit 0
fi
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

if [ -w /dev/kvm ]; then
  accel="-accel kvm -cpu host,pmu=on"
else
  accel="-accel tcg -cpu max,pmu=on"
fi

set +e
# shellcheck disable=SC2086
timeout 180s "$qemu" \
  $accel -smp 1 -m 256 -display none -nodefaults \
  -monitor none -no-reboot -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/hard-lockup-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :
if [ "$status" -ne 33 ]; then
  echo "qemu hard-lockup probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'X64-HARD-LOCKUP-ABSENT' "$out/uart" >/dev/null; then
  echo "x64 hard-lockup NMI: NOT RUN, $("$qemu" --version | head -n 1) exposed no usable overflow counter and x2APIC pair"
  exit 0
fi
grep -Fx 'X64-HARD-LOCKUP' "$out/uart" >/dev/null

echo "x64 hard-lockup NMI: two production counter overflows while interrupts were masked passed"
