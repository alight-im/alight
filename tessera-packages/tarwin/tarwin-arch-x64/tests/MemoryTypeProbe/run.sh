#!/bin/sh
# Execute Tarwin's x64 page-attribute-table publication on QEMU. The measured
# path is the production live CPUID evidence read, IA32_PAT write/readback and
# idempotent already-exact republication. Hardware virtualization is the
# positive execution target; a processor model without a usable PAT reports
# NOT RUN rather than failing.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 memory types: NOT RUN, $qemu is not installed"
  exit 0
fi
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
timeout 180s "$qemu" \
  $accel -smp 1 -m 256 -display none -nodefaults \
  -monitor none -no-reboot -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/memory-type-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :
if [ "$status" -ne 33 ]; then
  echo "qemu memory-type probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'X64-MEMORY-TYPES-ABSENT' "$out/uart" >/dev/null; then
  echo "x64 memory types: NOT RUN, $("$qemu" --version | head -n 1) exposed no usable exact PAT"
  exit 0
fi
grep -Fx 'X64-MEMORY-TYPES' "$out/uart" >/dev/null

echo "x64 memory types: production PAT publication and exact idempotent readback passed"
