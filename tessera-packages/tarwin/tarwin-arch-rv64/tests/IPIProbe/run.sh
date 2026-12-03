#!/bin/sh
# Execute the rv64 kernel IPIs and secondary-hart start and stop on a
# two-hart QEMU machine: the package's Swift, compiled as kernel code is,
# starts a hart through SBI HSM into the package's secondary entry, sends
# and claims interrupt-file messages, masks them and stops the hart. The
# probe's own machine-mode firmware (Monitor.S) supplies the interrupt
# files and the HSM calls the emulator lacks.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 300s qemu-system-riscv64 \
  -machine spike -cpu rv64 -accel tcg -smp 2 -m 256M -nodefaults -nographic \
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

echo "rv64 IPIs: secondary start, reschedule, remote call, masking and stop passed"
