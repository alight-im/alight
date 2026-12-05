#!/bin/sh
# Execute the aarch64 SBSA generic-watchdog probe on QEMU's virt machine:
# exact register ownership by the production driver, dispatch refresh rules,
# first-stage timeout evidence and warning-state refusal on real watchdog
# hardware emulation.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${AARCH64_QEMU:-qemu-system-aarch64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "aarch64 generic watchdog: NOT RUN, no $qemu"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 30s "$qemu" \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -device sbsa-gwdt \
  -serial none -monitor none -kernel "$out/generic-watchdog-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu generic-watchdog probe exited with status $status" >&2
  exit 1
fi
if grep -Fq 'FAIL ' "$out/qemu.log"; then
  echo "qemu generic-watchdog probe reported failure" >&2
  exit 1
fi
grep -Fx 'AARCH64-GENERIC-WATCHDOG' "$out/qemu.log" >/dev/null

echo "aarch64 generic watchdog: identification, exact programming, dispatch service and first-stage timeout passed"
