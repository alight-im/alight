#!/bin/sh
# Execute Tarwin's x64 wired-interrupt programming on QEMU. The measured
# path is the package's live IOAPIC select/data programming and Entry.S's
# real interrupt entry: COM1's IRQ4 wire is routed to an IDT vector, delivery
# is taken through the production frame path and masked in the handler, a
# request raised while masked does not deliver, and unmasking permits a later
# edge through the same wire.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
accel=${TARWIN_X64_PROBE_ACCEL:-tcg}
cpu=Cascadelake-Server
if [ -z "${TARWIN_X64_PROBE_ACCEL:-}" ] && [ -w /dev/kvm ]; then
  accel=kvm
fi
[ "$accel" = kvm ] && cpu=host

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 wired interrupt: NOT RUN, no $qemu"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 30s "$qemu" \
  -accel "$accel" -cpu "$cpu" -smp 1 -m 128 -display none -nodefaults -monitor none -no-reboot \
  -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/wired-interrupt-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :

# isa-debug-exit returns ((value << 1) | 1): 0x10 is 33 on the pass path.
if [ "$status" -ne 33 ]; then
  echo "qemu wired-interrupt probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-WIRED-INTERRUPT' "$out/uart" >/dev/null
if grep -Fq 'FAIL ' "$out/uart"; then
  echo "x64 wired-interrupt probe reported failure" >&2
  exit 1
fi

echo "x64 wired interrupt: IOAPIC route programming, COM1 IRQ4 delivery, frame evidence and mask/unmask passed ($accel)"
