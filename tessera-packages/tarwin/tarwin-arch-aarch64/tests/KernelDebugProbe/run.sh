#!/bin/sh
# Execute the kernel debug probe on QEMU: a kernel that resets its debug
# state, takes a placed BRK, steps its own instructions, and stops at
# hardware breakpoints and watchpoints through the real vectors and trap
# frame (Tarwin section 28.5; decision AA-066).
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/kernel-debug-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu kernel debug probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-KERNEL-DEBUG' "$out/qemu.log" >/dev/null

echo "aarch64 kernel debug: placed break, four single steps, breakpoint and watchpoints stopped the kernel where expected"
