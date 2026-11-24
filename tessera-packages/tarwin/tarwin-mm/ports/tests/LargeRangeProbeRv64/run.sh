#!/bin/sh
# Run TarwinMM's large-object allocator over TarwinMMPorts' rv64 large
# range (Tarwin section 14.4, MM-218, MM-219) with translation on: QEMU's
# virt machine, the kernel in S-mode under the machine's firmware. The
# hart's table walk decides every access the probe makes to a payload, a
# guard page and a freed payload.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=${LARGE_RANGE_PROBE_OUT:-$(mktemp -d)}
[ -n "${LARGE_RANGE_PROBE_OUT:-}" ] || trap 'rm -rf "$out"' EXIT HUP INT TERM
mkdir -p "$out"

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-riscv64 \
  -machine virt -cpu rv64 -accel tcg -smp 1 -m 256M -nodefaults -nographic \
  -serial stdio -monitor none -kernel "$out/large-range-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
tr -d '\r' <"$out/qemu.log" >"$out/console.log"
cat "$out/console.log"
if [ "$status" -ne 0 ]; then
  echo "qemu rv64 large-range probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'TARWIN-MM-LARGE-RANGE-RV64' "$out/console.log" >/dev/null

echo "rv64 large kernel allocations: live payloads are reachable, guard pages and freed payloads take page faults"
