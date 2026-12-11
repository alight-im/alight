#!/bin/sh
# Execute the x64 performance-request port on QEMU: CPUID admission of the
# port's model-specific registers, refusal before a partial write, exact
# read-modify-write of an admitted control, the one-write desired/maximum
# collaborative form of IA32_HWP_REQUEST, maximum-only capping and
# restoration of the machine's request and enable registers. `X64_QEMU` names
# the emulator, `X64_PERFORMANCE_ACCEL` its accelerator and `X64_PERFORMANCE_CPU` its
# processor model; the default asks QEMU's most complete TCG model for
# Enhanced SpeedStep. A model without an admitted performance control is
# explicit non-evidence, not a failure.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 performance port: NOT RUN, $qemu is not installed"
  exit 0
fi
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

cpu=${X64_PERFORMANCE_CPU:-max,+est}
accel=${X64_PERFORMANCE_ACCEL:-tcg}
set +e
timeout 120s "$qemu" \
  -accel "$accel" -cpu "$cpu" -smp 1 -m 128 -display none -nodefaults \
  -monitor none -no-reboot -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/x64-performance-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :
if [ "$status" -ne 33 ]; then
  echo "qemu x64 performance-port probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'X64-PERFORMANCE-PORT-ABSENT' "$out/uart" >/dev/null; then
  echo "x64 performance port: NOT RUN, CPU model $cpu exposes no admitted performance control; set X64_PERFORMANCE_CPU"
  exit 0
fi
grep -Fx 'X64-PERFORMANCE-PORT' "$out/uart" >/dev/null

echo "x64 performance port: MSR admission, width refusal, exact field writes, collaborative maximum capping and restoration passed"
