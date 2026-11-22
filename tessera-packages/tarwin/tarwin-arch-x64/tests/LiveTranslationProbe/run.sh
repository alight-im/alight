#!/bin/sh
# Execute Tarwin's x64 translation code on QEMU's page-table walker: the
# kernel root, a direct map of 2 MiB and 1 GiB leaves, the switch from the
# boot loader's identity map and live table edits, all built by the
# package's Swift code compiled as kernel code is.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-x86_64 \
  -accel tcg -cpu max -smp 1 -m 2048 -display none -nodefaults \
  -monitor none -no-reboot -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/live-translation-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :
if [ "$status" -ne 33 ]; then
  echo "qemu live-translation probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-LIVE-TRANSLATION' "$out/uart" >/dev/null

echo "x64 live translation: kernel root, direct map, translation switch and live edits passed"
