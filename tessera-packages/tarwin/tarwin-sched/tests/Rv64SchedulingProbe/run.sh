#!/bin/sh
# Execute the scheduling probe on QEMU: kernel threads that never yield run
# under the scheduler, preempted only by the one-shot timer it programs
# (Tarwin sections 12 and 17.2). Time is counted in instructions (`-icount`),
# so the run does not depend on how busy the host is and an idle hart costs
# nothing. The image runs under the architecture package's machine-mode
# firmware, which supplies the extensions the emulator lacks; the timer rate
# is the one the emulator's device tree reports. Set TARWIN_PROBE_OUT to
# keep the image and the log.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
fdt=$here/../../../tarwin-time/tests/fdt.py
if [ -n "${TARWIN_PROBE_OUT:-}" ]; then
  out=$TARWIN_PROBE_OUT
  mkdir -p "$out"
else
  out=$(mktemp -d)
  trap 'rm -rf "$out"' EXIT HUP INT TERM
fi

sh "$here/build.sh" "$out"

qemu-system-riscv64 -machine "virt,dumpdtb=$out/virt.dtb" -cpu rv64 -accel tcg -smp 1 \
  -m 256M -nodefaults -display none >/dev/null 2>&1
frequency=$(python3 "$fdt" get -t u "$out/virt.dtb" /cpus timebase-frequency)

set +e
timeout 600s qemu-system-riscv64 \
  -machine virt -cpu rv64 -accel tcg -smp 1 -m 256M -nodefaults -nographic \
  -icount shift=4,align=off,sleep=off \
  -serial stdio -monitor none -bios "$out/scheduling-monitor.elf" \
  -kernel "$out/scheduling-probe.elf" \
  -device "loader,addr=0x801ff000,data=$frequency,data-len=4" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu scheduling probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-SCHEDULING' "$out/qemu.log" >/dev/null

echo "rv64 scheduling: threads ran under the scheduler on its one-shot timer"
