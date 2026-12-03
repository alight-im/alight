#!/bin/sh
# Run TarwinMM's large-object allocator over TarwinMMPorts' x64 large range
# (Tarwin section 14.4, MM-218, MM-219) with the kernel's tables in force:
# QEMU's q35 machine, the kernel in ring 0 in long mode. The processor's
# table walk decides every access the probe makes to a payload, a guard
# page and a freed payload.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=${LARGE_RANGE_PROBE_OUT:-$(mktemp -d)}
[ -n "${LARGE_RANGE_PROBE_OUT:-}" ] || trap 'rm -rf "$out"' EXIT HUP INT TERM
mkdir -p "$out"

sh "$here/build.sh" "$out"

rm -f "$out/uart"
set +e
timeout 120s qemu-system-x86_64 \
  -accel tcg -cpu max -smp 1 -m 256 -display none -nodefaults \
  -monitor none -no-reboot -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/large-range-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :
# The debug exit device turns the harness's 0x10 into status 33.
if [ "$status" -ne 33 ]; then
  echo "qemu x64 large-range probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'TARWIN-MM-LARGE-RANGE-X64' "$out/uart" >/dev/null

echo "x64 large kernel allocations: live payloads are reachable, guard pages and freed payloads take page faults"
