#!/bin/sh
# Execute the multiprocessor scheduling probe on QEMU: kernel threads that
# never yield run under the scheduler on four processors, placed at wake-up,
# pulled by idle processors and moved by periodic balancing, each processor
# preempted only by the one-shot timer programmed for it and by the
# reschedule interrupt (Tarwin sections 12 and 17.2). Time is counted in
# instructions (`-icount`), so the run does not depend on how busy the host
# is and an idle processor costs nothing. Set TARWIN_PROBE_OUT to keep the
# image and the log.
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
timeout 600s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 4 -m 128M -nodefaults -nographic \
  -icount shift=4,align=off,sleep=off \
  -serial none -monitor none -kernel "$out/smp-scheduling-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu multiprocessor scheduling probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-SMP-SCHEDULING' "$out/qemu.log" >/dev/null

echo "aarch64 multiprocessor scheduling: threads ran under the scheduler on four processors"
