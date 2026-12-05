#!/bin/sh
# Execute Tarwin's aarch64 hardware dirty-state update on QEMU's page-table
# walker: TCR_EL2 programs HA and HD in the direct permission layout, reads
# through a clean dirty-tracked user leaf leave it clean, and the first write
# completes while the walker publishes the exact dirty DBM encoding. Software
# then consumes and re-arms the evidence and a second write is observed again,
# all through the package's own translation code compiled as kernel code is.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/hardware-dirty-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu hardware-dirty probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-HARDWARE-DIRTY' "$out/qemu.log" >/dev/null

echo "aarch64 hardware dirty state: exact HA+HD control, non-dirtying reads, write update and re-arm passed"
