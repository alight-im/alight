#!/bin/sh
# Execute the kernel floating-point probe on QEMU: kernel vector code inside
# a bracket, interrupted by handlers with brackets of their own, leaves the
# interrupted thread's vector state exactly as it was (Tarwin sections 8.1
# rule 2 and 12.10 rule 2).
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

# The kernel half of the image names no vector register outside the entry
# routines; only the harness's own vector code does.
sh "$here/../check-image-general-registers.sh" "$out/kernel-fp-probe.elf" "$out/allowed.symbols"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/kernel-fp-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu kernel floating-point probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-KERNEL-FLOATING-POINT' "$out/qemu.log" >/dev/null

echo "aarch64 kernel floating point: brackets nested by call and by interrupt restored every level's state"
