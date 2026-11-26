#!/bin/sh
# Execute the replicated kernel debug probe on two QEMU CPUs: one session's
# breakpoint and watchpoint stop each CPU through the real vectors and trap
# frame, with machine-wide resources intersected before use (Tarwin sections
# 5.1 and 28.5; decisions AA-066 and AA-067).
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s "${QEMU:-qemu-system-aarch64}" \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 2 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/kernel-debug-smp-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu kernel debug SMP probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-KERNEL-DEBUG-SMP' "$out/qemu.log" >/dev/null

echo "aarch64 kernel debug SMP: one breakpoint and one watchpoint replicated to two CPUs stopped on each CPU"
