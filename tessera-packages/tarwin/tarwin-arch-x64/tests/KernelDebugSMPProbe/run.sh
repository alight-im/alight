#!/bin/sh
# Execute the replicated x64 kernel-debug session on two QEMU CPUs: one
# session's execution breakpoint and write watchpoint are programmed through
# the production register boundary on each CPU and report on the CPU that
# executed the matching instruction or access, through the real vector
# entries and trap frame (Tarwin sections 5.1 and 28.5).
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
  -kernel "$out/kernel-debug-smp-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :
if [ "$status" -ne 33 ]; then
  echo "qemu kernel-debug SMP probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-KERNEL-DEBUG-SMP' "$out/uart" >/dev/null

echo "x64 kernel debug SMP: one breakpoint and one watchpoint replicated to two CPUs reported on each CPU passed"
