#!/bin/sh
# Execute Tarwin's aarch64 firmware idle states on QEMU: PSCI CPU_SUSPEND
# through tarwin_aarch64_cpu_suspend against a firmware stand-in at EL3 that
# really discards the CPU's registers for a power-down state and restarts the
# CPU at the resume entry with the MMU off.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=on,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -bios "$out/reset.bin" \
  -device loader,file="$out/firmware-idle-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu firmware-idle probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-FIRMWARE-IDLE' "$out/qemu.log" >/dev/null

echo "aarch64 firmware idle: standby, power-down with full register restore, early wake, firmware errors and refusals passed"
