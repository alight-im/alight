#!/bin/sh
# Execute Tarwin's x64 kernel IPIs on QEMU with two CPUs: a reschedule
# reaches only the CPU named, a kcore remote call runs on the other CPU, an
# interrupt-masking lock holds both back, and stop, sent as an NMI, goes
# through that lock. The x2APIC needs a processor model that has it:
# hardware virtualization when the host offers it.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

if [ -w /dev/kvm ]; then
  accel="-accel kvm -cpu host"
else
  accel="-accel tcg -cpu max"
fi

set +e
# shellcheck disable=SC2086
timeout 180s qemu-system-x86_64 \
  $accel -smp 2 -m 256 -display none -nodefaults \
  -monitor none -no-reboot -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/ipi-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :
if [ "$status" -ne 33 ]; then
  echo "qemu IPI probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-IPI' "$out/uart" >/dev/null

echo "x64 kernel IPIs: reschedule, remote call, masking and NMI stop on two CPUs passed"
