#!/bin/sh
# Execute the rv64 kernel IPIs, Zawrs store waiting and secondary-hart
# start and stop on a two-hart QEMU machine: the package's Swift, compiled
# as kernel code is, starts a hart through SBI HSM into the package's
# secondary entry, sends and claims interrupt-file messages, masks them,
# wakes a hart waiting on a reservation by storing to its wake word and
# stops the hart. The probe's own machine-mode firmware (Monitor.S)
# supplies the interrupt files and the HSM calls the emulator lacks.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}
cpu=rv64,zawrs=on

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 IPI: NOT RUN, no $qemu"
  exit 0
fi
preflight=$(mktemp)
"$qemu" -machine spike -cpu "$cpu" -accel tcg -nodefaults -nographic \
  -monitor none -serial none -bios none -S </dev/null >"$preflight" 2>&1 &
probe=$!
sleep 1
if kill -0 "$probe" 2>/dev/null; then
  kill "$probe" 2>/dev/null || true
  wait "$probe" 2>/dev/null || true
  rm -f "$preflight"
else
  wait "$probe" 2>/dev/null || true
  echo "rv64 IPI: NOT RUN, $("$qemu" --version | head -n 1) has no Zawrs; set RV64_QEMU to one that does"
  cat "$preflight"
  rm -f "$preflight"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 300s "$qemu" \
  -machine spike -cpu "$cpu" -accel tcg -smp 2 -m 256M -nodefaults -nographic \
  -serial stdio -monitor none -bios "$out/ipi-monitor.elf" \
  -kernel "$out/ipi-probe.elf" >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu IPI probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-IPI' "$out/qemu.log" >/dev/null

echo "rv64 IPIs: secondary start, reschedule, remote call, store wait, masking and stop passed"
