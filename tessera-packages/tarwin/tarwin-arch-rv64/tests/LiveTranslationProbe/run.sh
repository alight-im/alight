#!/bin/sh
# Execute the rv64 translation code on QEMU's page-table walker: build the
# kernel root and its direct map, move the boot hart from satp = 0 onto it
# through the transition root, and edit a live user root. The package's
# Swift runs compiled as kernel code is.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-riscv64 \
  -machine virt -cpu rv64 -accel tcg -smp 1 -m 2048M -nodefaults -nographic \
  -serial stdio -monitor none -kernel "$out/live-translation-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu live-translation probe exited with status $status" >&2
  exit 1
fi
# OpenSBI's console ends every line it is given with a carriage return too.
tr -d '\r' <"$out/qemu.log" | grep -Fx 'RV64-LIVE-TRANSLATION' >/dev/null

echo "rv64 live translation: kernel root, direct map, translation switch and live edits passed"
if tr -d '\r' <"$out/qemu.log" | grep -Fx 'RV64-ASID-SWITCHES' >/dev/null; then
  echo "rv64 ASID switches under the generation allocator passed"
else
  echo "rv64 ASID switches: the hart implements no ASIDs; switches without them passed"
fi
