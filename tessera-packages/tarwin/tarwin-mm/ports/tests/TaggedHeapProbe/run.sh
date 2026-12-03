#!/bin/sh
# Run TarwinMM's kernel heap, tagged through TarwinMMPorts, on a processor
# that enforces memory tags (Tarwin section 14.3): QEMU's virt machine with
# tag storage, the kernel at EL2. The processor's tag check decides every
# access the probe makes through a pointer the heap returned.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=${TAGGED_HEAP_PROBE_OUT:-$(mktemp -d)}
[ -n "${TAGGED_HEAP_PROBE_OUT:-}" ] || trap 'rm -rf "$out"' EXIT HUP INT TERM
mkdir -p "$out"

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on,mte=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/tagged-heap-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu tagged-heap probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'TARWIN-MM-TAGGED-HEAP' "$out/qemu.log" >/dev/null

echo "tagged kernel heap: live pointers reach their objects, freed and foreign pointers take synchronous tag check faults"
