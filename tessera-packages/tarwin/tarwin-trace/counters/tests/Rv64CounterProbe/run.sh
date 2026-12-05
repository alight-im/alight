#!/bin/sh
# Execute the counter probe on a QEMU hart over the machine's own firmware:
# the SBI performance monitoring extension configures, starts, stops and
# forgets the hart's counters, the counter CSRs count cycles and
# instructions for system and thread sessions, the privilege filter counts
# nothing for user mode, and a programmable counter overflows once a period
# into the samples a session reads (Tarwin section 28.3).
#
# RV64_QEMU names the emulator to use; EMBEDDED_SWIFTC names the swift.org
# toolchain compiler when the `swiftc` on PATH cannot build freestanding
# Embedded Swift. Without QEMU or such a compiler the probe reports that it
# did not run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}
machine=virt
cpu=rv64,sscofpmf=on,zicntr=on,zihpm=on

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 counters: NOT RUN, no $qemu"
  exit 0
fi
if ! "$qemu" -machine "$machine" -cpu "$cpu" -accel tcg -nodefaults -nographic \
  -monitor none -serial none -S </dev/null >/dev/null 2>&1 &
then :; fi
probe=$!
sleep 1
if kill -0 "$probe" 2>/dev/null; then
  kill "$probe" 2>/dev/null || true
  wait "$probe" 2>/dev/null || true
else
  wait "$probe" 2>/dev/null || true
  echo "rv64 counters: NOT RUN, $("$qemu" --version | head -n 1) has no hart with Sscofpmf and Zihpm; set RV64_QEMU to one that does"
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
  -machine "$machine" -cpu "$cpu" -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial stdio -monitor none -kernel "$out/counter-probe.elf" \
  -icount shift=0 \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu counter probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-COUNTERS' "$out/qemu.log" >/dev/null

echo "rv64 counters: cycles and instructions per session, the privilege filter, one sample a period and a stopped counter still through the machine firmware's performance monitoring extension"
