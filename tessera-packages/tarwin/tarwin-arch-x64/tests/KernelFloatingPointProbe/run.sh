#!/bin/sh
# Execute Tarwin's x64 kernel floating-point bracket on QEMU: kernel vector
# code inside a bracket is interrupted by local APIC timer handlers that run
# vector code inside brackets of their own, brackets nest by call, and every
# level's registers, MXCSR and x87 state come back bit for bit. AVX and the
# x2APIC need a processor model that has them: hardware virtualization when
# the host offers it.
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
  $accel -smp 1 -m 256 -display none -nodefaults \
  -monitor none -no-reboot -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/kernel-floating-point-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :
if [ "$status" -ne 33 ]; then
  echo "qemu kernel floating-point probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-KERNEL-FLOATING-POINT' "$out/uart" >/dev/null

echo "x64 kernel floating point: nested and interrupted brackets keep every level's state passed"
