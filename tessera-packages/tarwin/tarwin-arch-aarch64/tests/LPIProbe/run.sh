#!/bin/sh
# Execute the LPI probe on QEMU: message-signalled interrupts translated by the ITS
# and delivered as LPIs (Tarwin section 18.1).
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/lpi-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu LPI probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-LPI' "$out/qemu.log" >/dev/null

echo "aarch64 LPIs: ITS-translated events delivered, held by the interrupt mask, disabled, cleared and re-enabled"
