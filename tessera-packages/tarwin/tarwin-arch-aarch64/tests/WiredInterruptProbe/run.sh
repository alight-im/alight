#!/bin/sh
# Execute the wired-interrupt probe on QEMU: software-injected edge SPIs and
# the PL031 real-time clock's level wire routed through the production GICv3
# distributor operations and delivered through the production exception entry.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/wired-interrupt-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu wired-interrupt probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-WIRED-INTERRUPT' "$out/qemu.log" >/dev/null
if grep -Fq 'FAIL ' "$out/qemu.log"; then
  echo "qemu wired-interrupt probe reported failure" >&2
  exit 1
fi

echo "aarch64 wired interrupts: exact SPI routing, priority order, mask preservation and the PL031 level wire passed"
