#!/bin/sh
# Execute the rv64 trap path under preemption on QEMU: a timer interrupt and
# a system call each move their frame off the per-CPU exception stack and
# switch threads, with kernel and user threads. The package's Swift runs
# compiled as kernel code is, under the probe's own machine-mode firmware
# (Monitor.S), which supplies the extensions the emulator lacks.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 300s qemu-system-riscv64 \
  -machine virt -cpu rv64 -accel tcg -smp 1 -m 256M -nodefaults -nographic \
  -serial stdio -monitor none -bios "$out/preemption-monitor.elf" \
  -kernel "$out/preemption-probe.elf" >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu preemption probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-PREEMPTION' "$out/qemu.log" >/dev/null

echo "rv64 preemption: timer and system-call thread work on kernel and user threads passed"
