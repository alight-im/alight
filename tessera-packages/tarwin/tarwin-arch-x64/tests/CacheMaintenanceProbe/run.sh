#!/bin/sh
# Execute x64 cache-line maintenance on QEMU. The measured image runs the
# architecture package's production CPUID/range/selection code in Embedded
# Swift and retires the real CLFLUSH entry on every line of an unaligned
# range. Where the processor enumerates CLFLUSHOPT, CLWB or CLDEMOTE it
# retires those exact encodings as well and proves their completion fences.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 cache maintenance: NOT RUN, $qemu is not installed"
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
timeout 60s "$qemu" \
  $accel -smp 1 -m 128 -display none -nodefaults -monitor none -no-reboot \
  -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/cache-maintenance-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :

if grep -Fx 'X64-CACHE-MAINTENANCE-ABSENT' "$out/uart" >/dev/null 2>&1; then
  echo "x64 cache maintenance: NOT RUN, the processor has no exact CLFLUSH line evidence"
  exit 0
fi

# isa-debug-exit returns ((value << 1) | 1): 0x10 is 33 on the pass path.
if [ "$status" -ne 33 ]; then
  echo "qemu cache-maintenance probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-CACHE-MAINTENANCE' "$out/uart" >/dev/null
grep -Fx 'X64-CACHE-NOTE f' "$out/uart" >/dev/null
grep -Fx 'X64-CACHE-NOTE r' "$out/uart" >/dev/null
if grep -Fq 'FAIL ' "$out/uart"; then
  echo "x64 cache-maintenance probe reported failure" >&2
  exit 1
fi

optional=$(grep -E '^X64-CACHE-NOTE [owd]$' "$out/uart" 2>/dev/null | wc -l | tr -d ' ')
if [ "$optional" -eq 3 ]; then
  echo "x64 cache maintenance: unaligned range execution, CLFLUSH, CLFLUSHOPT, CLWB, CLDEMOTE and completion fencing passed"
else
  echo "x64 cache maintenance: unaligned range execution, CLFLUSH and completion fencing passed; $optional optimized encoding families enumerated"
fi
