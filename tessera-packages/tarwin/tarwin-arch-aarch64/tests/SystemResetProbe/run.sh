#!/bin/sh
# Execute the aarch64 PSCI terminal power transitions on QEMU's virt machine:
# SYSTEM_RESET re-enters this image with its RAM witness intact, SYSTEM_RESET2
# does so for the architectural warm reset, and SYSTEM_OFF then terminates
# the virtual machine. The pass line is emitted only after both reset
# generations have re-entered and validated the exact witness; a refusal of
# the final power-off is reported as FAIL after it, so both checks matter.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 30s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/system-reset-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu system-reset probe exited with status $status" >&2
  exit 1
fi
if grep -q '^FAIL' "$out/qemu.log"; then
  echo "qemu system-reset probe reported failure" >&2
  exit 1
fi
if grep -Fx 'AARCH64-SYSTEM-RESET' "$out/qemu.log" >/dev/null; then
  echo "aarch64 system reset: SYSTEM_RESET, SYSTEM_RESET2 and SYSTEM_OFF passed"
elif grep -Fx 'AARCH64-SYSTEM-RESET-NO-RESET2' "$out/qemu.log" >/dev/null; then
  echo "aarch64 system reset: SYSTEM_RESET and SYSTEM_OFF passed; SYSTEM_RESET2 not present"
else
  echo "qemu system-reset probe produced no pass evidence" >&2
  exit 1
fi
