#!/bin/sh
# Execute Tarwin's x64 preemption path on QEMU: a local APIC timer interrupt
# and a system call each leave the per-CPU exception stack for the thread's
# own kernel stack and switch threads there, with kernel and user threads
# keeping every register. The x2APIC and its timer need a processor model
# that has them: hardware virtualization when the host offers it.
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
  -kernel "$out/preemption-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :
if [ "$status" -ne 33 ]; then
  echo "qemu preemption probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-PREEMPTION' "$out/uart" >/dev/null

echo "x64 preemption: timer and system-call thread work on kernel and user threads passed"
