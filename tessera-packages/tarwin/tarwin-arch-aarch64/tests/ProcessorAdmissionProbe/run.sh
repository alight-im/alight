#!/bin/sh
# Execute live aarch64 processor admission on QEMU's virt machine: exact
# identity-register capture plus the mandatory W0 and address-width facts
# consumed by the production admission decoder.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${AARCH64_QEMU:-qemu-system-aarch64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "aarch64 processor admission: NOT RUN, no $qemu"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 30s "$qemu" \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/processor-admission-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu processor-admission probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-PROCESSOR-ADMISSION' "$out/qemu.log" >/dev/null

echo "aarch64 processor admission: live identity capture, mandatory features and address-width evidence passed"
