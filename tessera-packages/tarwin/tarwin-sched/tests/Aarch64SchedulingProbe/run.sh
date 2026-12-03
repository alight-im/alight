#!/bin/sh
# Execute the scheduling probe on QEMU: kernel threads that never yield run
# under the scheduler, preempted only by the one-shot timer it programs
# (Tarwin sections 12 and 17.2). Time is counted in instructions (`-icount`),
# so the run does not depend on how busy the host is and an idle processor
# costs nothing. Set TARWIN_PROBE_OUT to keep the image and the log.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if [ -n "${TARWIN_PROBE_OUT:-}" ]; then
  out=$TARWIN_PROBE_OUT
  mkdir -p "$out"
else
  out=$(mktemp -d)
  trap 'rm -rf "$out"' EXIT HUP INT TERM
fi

sh "$here/build.sh" "$out"

set +e
timeout 300s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -icount shift=4,align=off,sleep=off \
  -serial none -monitor none -kernel "$out/scheduling-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu scheduling probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-SCHEDULING' "$out/qemu.log" >/dev/null

echo "aarch64 scheduling: threads ran under the scheduler on its one-shot timer"
