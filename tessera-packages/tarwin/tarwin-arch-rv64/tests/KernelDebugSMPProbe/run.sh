#!/bin/sh
# Execute rv64 kernel-debug evidence on two QEMU harts: hart 1 starts
# through SBI HSM into the package's secondary entry, and both harts execute
# the two architectural environment-break encodings through the production
# trap-entry object, with classification, exact resumption and debugger
# frame mutation attributing to the hart that trapped (Tarwin sections 5.1
# and 28.5). The probe's own machine-mode firmware (Monitor.S) supplies the
# HSM calls the emulator lacks.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 300s qemu-system-riscv64 \
  -machine spike -cpu rv64 -accel tcg -smp 2 -m 256M -nodefaults -nographic \
  -serial stdio -monitor none -bios "$out/kernel-debug-smp-monitor.elf" \
  -kernel "$out/kernel-debug-smp-probe.elf" >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu kernel-debug SMP probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-KERNEL-DEBUG-SMP' "$out/qemu.log" >/dev/null

echo "rv64 kernel debug SMP: both break encodings stop, classify, resume and mutate on each of two harts passed"
