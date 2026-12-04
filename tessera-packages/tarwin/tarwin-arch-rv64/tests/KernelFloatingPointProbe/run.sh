#!/bin/sh
# Execute Tarwin's rv64 kernel floating-point bracket on QEMU: kernel
# floating-point code inside a bracket is interrupted by timer handlers that
# replace every floating-point and vector register inside brackets of their
# own, brackets nest by call, and every level's registers and control state
# come back bit for bit. The package's Swift runs compiled as kernel code
# is, under the preemption probe's machine-mode firmware, which supplies the
# vector instructions the emulator lacks.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 300s qemu-system-riscv64 \
  -machine virt -cpu rv64 -accel tcg -smp 1 -m 256M -nodefaults -nographic \
  -serial stdio -monitor none -bios "$out/kernel-floating-point-monitor.elf" \
  -kernel "$out/kernel-floating-point-probe.elf" >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu kernel floating-point probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-KERNEL-FLOATING-POINT' "$out/qemu.log" >/dev/null

echo "rv64 kernel floating point: nested and interrupted brackets keep every level's state passed"
