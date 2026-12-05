#!/bin/sh
# Execute Tarwin's x64 interrupt-remapped wired routing on QEMU. The measured
# path is the package's live VT-d IQA/IQT/IRTA/GCMD/GSTS programming, the IRTE
# and remappable IOAPIC route it publishes, global and selective queued
# interrupt-entry invalidation and Entry.S's real interrupt entry: COM1's
# IRQ4 wire reaches the IRTE's vector and x2APIC destination, delivery is
# masked in the handler, a request raised while masked does not deliver, and
# after a validated IRTE retarget and queued invalidation a later edge arrives
# only at the replacement vector.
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
  echo "x64 remapped interrupt: NOT RUN, no $qemu"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 30s "$qemu" \
  -accel "$accel" -cpu "$cpu" -smp 1 -m 128 -display none -nodefaults -monitor none -no-reboot \
  -machine q35 \
  -device intel-iommu,intremap=on,eim=on \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/remapped-interrupt-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :

# isa-debug-exit returns ((value << 1) | 1): 0x10 is 33 on the pass path.
if [ "$status" -ne 33 ]; then
  echo "qemu remapped-interrupt probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-REMAPPED-INTERRUPT' "$out/uart" >/dev/null
if grep -Fq 'FAIL ' "$out/uart"; then
  echo "x64 remapped-interrupt probe reported failure" >&2
  exit 1
fi

echo "x64 remapped interrupt: VT-d cold start, global and selective queued IRTE invalidation, replacement-vector delivery, frame evidence and mask/unmask passed ($accel)"
