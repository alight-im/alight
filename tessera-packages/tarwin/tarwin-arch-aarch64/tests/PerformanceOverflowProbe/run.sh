#!/bin/sh
# Execute fixed-bitmap aarch64 PMU overflow routing on QEMU's virt machine:
# the hard-lockup counter and a sampling performance counter arrive in one
# shared performance interrupt bitmap, production Swift proves and restarts
# both owners, the sample carries bounded frame-pointer evidence, restart
# continuity repeats, the watchdog priority passes the ordinary priority mask
# and production disarm is silent.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${AARCH64_QEMU:-qemu-system-aarch64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "aarch64 PMU overflow routing: NOT RUN, no $qemu"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 30s "$qemu" \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/perf-overflow-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu PMU overflow probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'AARCH64-PERF-OVERFLOW-ABSENT' "$out/qemu.log" >/dev/null; then
  echo "aarch64 PMU overflow routing: NOT RUN, this CPU model lacks two architected overflow-capable counters"
  exit 0
fi
if grep -E 'AARCH64-PERF-OVERFLOW-.*(FAILED|TIMEOUT)' "$out/qemu.log" >/dev/null; then
  echo "aarch64 PMU overflow probe reported failure" >&2
  exit 1
fi
grep -Fx 'AARCH64-PERF-OVERFLOW-EXACT' "$out/qemu.log" >/dev/null

echo "aarch64 PMU overflow routing: one shared bitmap, production ownership, sampling, restart, priority and disarm passed"
