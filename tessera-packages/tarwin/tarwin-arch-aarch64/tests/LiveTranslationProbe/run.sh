#!/bin/sh
# Execute Tarwin's aarch64 translation code on QEMU's page-table walker: the
# kernel root, 32 MiB direct-map blocks, the MMU-enable transition and live
# table edits, all built by the package's Swift code compiled as kernel code
# is.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/live-translation-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu live-translation probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-LIVE-TRANSLATION' "$out/qemu.log" >/dev/null

echo "aarch64 live translation: kernel root, direct map, MMU enable, live edits and ASID-tagged root switches passed"
