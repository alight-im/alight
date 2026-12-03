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

# run <accelerator> <cpu model>: one boot of the probe.
run() {
  rm -f "$out/uart"
  set +e
  timeout 120s qemu-system-x86_64 \
    -accel "$1" -cpu "$2" -smp 1 -m 2048 -display none -nodefaults \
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
    echo "qemu live-translation probe ($1) exited with status $status" >&2
    exit 1
  fi
  grep -Fx 'X64-LIVE-TRANSLATION' "$out/uart" >/dev/null
}

pcids=
run tcg max
if grep -Fx 'X64-PCID-SWITCHES' "$out/uart" >/dev/null; then pcids=emulated; fi
# The host's own CPU keeps translations across a CR3 load that asks for it,
# which no emulated one is known to: there a PCID wrongly kept is observed.
if [ -w /dev/kvm ] && [ "$(uname -m)" = x86_64 ]; then
  run kvm host
  if grep -Fx 'X64-PCID-SWITCHES' "$out/uart" >/dev/null; then pcids=hardware; fi
fi

echo "x64 live translation: kernel root, direct map, translation switch and live edits passed"
case $pcids in
  "") echo "x64 PCID switches: no CPU with PCIDs to run them on; the refusal without PCIDs passed" ;;
  *) echo "x64 PCID switches under the generation allocator passed ($pcids CPU)" ;;
esac
