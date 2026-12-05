#!/bin/sh
# Execute the counter probe on a QEMU x64 CPU with architectural performance
# monitoring: cycle and instruction counts for system and thread sessions,
# the privilege filter, one sample a counter period, and a stopped counter
# that does not count (Tarwin section 28.3).
#
# X64_QEMU names the emulator to use; EMBEDDED_SWIFTC names the swift.org
# toolchain compiler when the `swiftc` on PATH cannot build freestanding
# Embedded Swift. Without QEMU or such a compiler the probe reports that it
# did not run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
cpu=max,vendor=GenuineIntel,pmu=on

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 counters: NOT RUN, no $qemu"
  exit 0
fi
if ! "$qemu" -machine q35 -cpu "$cpu" -accel tcg -nodefaults -nographic \
  -monitor none -serial none -S </dev/null >/dev/null 2>&1 &
then :; fi
probe=$!
sleep 1
if kill -0 "$probe" 2>/dev/null; then
  kill "$probe" 2>/dev/null || true
  wait "$probe" 2>/dev/null || true
else
  wait "$probe" 2>/dev/null || true
  echo "x64 counters: NOT RUN, $("$qemu" --version | head -n 1) has no CPU model with architectural performance monitoring; set X64_QEMU to one that does"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

if ! sh "$here/build.sh" "$out" >"$out/build.log" 2>&1; then
  cat "$out/build.log" >&2
  exit 1
fi

set +e
timeout 120s "$qemu" \
  -machine q35 -cpu "$cpu" -accel tcg -smp 1 -m 256M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/counter-probe.elf" \
  -icount shift=0 \
  -chardev stdio,id=probe -device isa-debugcon,iobase=0xe9,chardev=probe \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 33 ]; then
  echo "qemu x64 counter probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-COUNTERS' "$out/qemu.log" >/dev/null

echo "x64 counters: cycles and instructions per session, the privilege filter, one sample a period and a stopped counter passed on architectural performance monitoring"
