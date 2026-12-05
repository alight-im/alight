#!/bin/sh
# Execute the cache-maintenance probe on QEMU: exact production validation and
# architectural clean/flush/invalidate sequences over cacheable translated
# memory, with semihosting used only as harness output and exit.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/cache-maintenance-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu cache-maintenance probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-CACHE-MAINTENANCE' "$out/qemu.log" >/dev/null
if grep -Fq 'FAIL ' "$out/qemu.log"; then
  echo "qemu cache-maintenance probe reported failure" >&2
  exit 1
fi

echo "aarch64 cache maintenance: exact-range clean, flush and whole-line invalidate passed"
