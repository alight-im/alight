#!/bin/sh
# Execute Tarwin's switch of the x64 boot CPU from four-level to five-level
# paging on QEMU: the hop root, the published switch page, the mode change
# and the continuation at an address only five-level paging translates, all
# by the package's Swift code compiled as kernel code is. X64_QEMU names
# another emulator.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
qemu=${X64_QEMU:-qemu-system-x86_64}

sh "$here/build.sh" "$out"

# run <accelerator> <cpu model>: one boot of the probe.
run() {
  rm -f "$out/uart"
  set +e
  timeout 120s "$qemu" \
    -accel "$1" -cpu "$2" -smp 1 -m 256 -display none -nodefaults \
    -monitor none -no-reboot -machine q35 \
    -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
    -serial "file:$out/uart" \
    -kernel "$out/five-level-paging-probe.elf" \
    >"$out/qemu.log" 2>&1
  status=$?
  set -e
  cat "$out/qemu.log"
  cat "$out/uart" 2>/dev/null || :
  if [ "$status" -ne 33 ]; then
    echo "qemu five-level paging probe ($1, $2) exited with status $status" >&2
    exit 1
  fi
}

# A CPU without five-level paging: the switch refuses and nothing changes.
run tcg max,la57=off
grep -Fx 'X64-FIVE-LEVEL-UNAVAILABLE' "$out/uart" >/dev/null
echo "x64 five-level paging: refusal on a CPU without it passed"

run tcg max
if grep -Fx 'X64-FIVE-LEVEL-UNAVAILABLE' "$out/uart" >/dev/null; then
  echo "x64 five-level paging switch: NOT RUN ($qemu emulates no CPU with five-level paging)"
  exit 0
fi
grep -Fx 'X64-FIVE-LEVEL-PAGING' "$out/uart" >/dev/null
echo "x64 five-level paging: switch from four-level long mode passed"
