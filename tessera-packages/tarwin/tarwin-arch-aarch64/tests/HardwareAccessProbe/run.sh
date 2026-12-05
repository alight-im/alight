#!/bin/sh
# Execute Tarwin's aarch64 hardware access-flag update on QEMU's page-table
# walker: TCR_EL2 programs exactly HA and never HD, and a user leaf whose
# access flag software cleared in memory is re-set by the walker itself on
# the next read or write, without the access-flag fault a software contract
# would raise, all through the package's own translation code compiled as
# kernel code is.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/hardware-access-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu hardware-access probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-HARDWARE-ACCESS' "$out/qemu.log" >/dev/null

echo "aarch64 hardware access: exact HA-only control and walker access-flag update passed"
