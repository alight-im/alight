#!/bin/sh
# Execute the IPI probe on two QEMU CPUs: reschedule, remote-call and stop
# interrupts between them through the GICv3 (Tarwin section 18.3).
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 2 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/ipi-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu IPI probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-IPI' "$out/qemu.log" >/dev/null

echo "aarch64 IPIs: reschedule, remote calls and a stop through the ordinary interrupt mask on two CPUs"
