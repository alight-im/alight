#!/bin/sh
# Run the panic sequence, the lockup detectors and the hardware watchdog on
# a four-CPU machine across warm resets (QEMU's sbsa-ref; see Probe.swift).
# The instruction counter drives the machine's clock, so the 10 s, 20 s and
# 30 s intervals are the machine's own time and do not depend on host load.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 600s qemu-system-aarch64 \
  -machine sbsa-ref -accel tcg -smp 4 -m 1G -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/live-panic-probe.elf" \
  -icount shift=10,sleep=off \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu live panic probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'TARWIN-PANIC-LIVE' "$out/qemu.log" >/dev/null

echo "aarch64 live panic: lockup and stack-guard panics, records across warm reset and watchdog reset passed"
