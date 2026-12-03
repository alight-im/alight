#!/bin/sh
# Execute the counter probe on a QEMU CPU with a PMUv3 unit: cycle and
# instruction counts for system and thread sessions, the privilege filter,
# and sampling by counter overflow (Tarwin section 28.3). The instruction
# counter of QEMU's unit exists only with a fixed instruction clock.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -icount shift=0 -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/counter-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu counter probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-COUNTERS' "$out/qemu.log" >/dev/null

echo "aarch64 counters: cycles and instructions per session, the privilege filter, and one sample a period on a PMUv3 unit"
