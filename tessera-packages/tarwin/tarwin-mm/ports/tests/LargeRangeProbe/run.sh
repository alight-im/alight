#!/bin/sh
# Run TarwinMM's large-object allocator over TarwinMMPorts' aarch64 large
# range (Tarwin section 14.4, MM-218, MM-219) with translation on: QEMU's
# virt machine, the kernel at EL2. The processor's table walk decides every
# access the probe makes to a payload, a guard page and a freed payload.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=${LARGE_RANGE_PROBE_OUT:-$(mktemp -d)}
[ -n "${LARGE_RANGE_PROBE_OUT:-}" ] || trap 'rm -rf "$out"' EXIT HUP INT TERM
mkdir -p "$out"

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on,mte=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/large-range-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu large-range probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'TARWIN-MM-LARGE-RANGE' "$out/qemu.log" >/dev/null

echo "large kernel allocations: live payloads are reachable, guard pages and freed payloads take translation faults"
