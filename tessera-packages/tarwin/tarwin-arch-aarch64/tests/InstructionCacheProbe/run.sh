#!/bin/sh
# Execute the instruction-cache probe on QEMU: replacement instructions in
# cacheable translated memory are republished through the production exact
# range primitive and executed at the same address.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/instruction-cache-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu instruction-cache probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-INSTRUCTION-CACHE' "$out/qemu.log" >/dev/null
if grep -Fq 'FAIL ' "$out/qemu.log"; then
  echo "qemu instruction-cache probe reported failure" >&2
  exit 1
fi

echo "aarch64 instruction cache: exact line-crossing written-code republication passed"
