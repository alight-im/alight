#!/bin/sh
# Execute the preemption probe on QEMU: timer interrupts through the GICv3
# preempt kernel and user threads, and a system call sleeps, on the
# interrupted thread's own kernel stack (Tarwin sections 8.3, 12.9 and 18).
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/preemption-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu preemption probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-PREEMPTION' "$out/qemu.log" >/dev/null

echo "aarch64 preemption: kernel and user threads preempted and a system call slept on thread stacks"
