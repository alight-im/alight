#!/bin/sh
# Execute Tarwin's x64 retired-instruction meter on QEMU. The measured path is
# the production CPUID discovery, counter selection, MSR programming, arming
# and widening implementation: ring-zero work must advance the meter across
# two independent intervals while every ownership readback remains exact.
# Hardware virtualization with the host PMU is the positive execution target;
# a processor model without a usable instructions-retired counter reports
# NOT RUN rather than failing.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 instruction meter: NOT RUN, $qemu is not installed"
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
  -kernel "$out/instruction-meter-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :
if [ "$status" -ne 33 ]; then
  echo "qemu instruction-meter probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'X64-INSTRUCTION-METER-ABSENT' "$out/uart" >/dev/null; then
  echo "x64 instruction meter: NOT RUN, $("$qemu" --version | head -n 1) exposed no usable instructions-retired counter"
  exit 0
fi
grep -Fx 'X64-INSTRUCTION-METER' "$out/uart" >/dev/null

echo "x64 instruction meter: production MSR programming and widened kernel-mode counting passed"
