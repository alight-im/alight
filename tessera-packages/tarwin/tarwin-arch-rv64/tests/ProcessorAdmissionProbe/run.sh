#!/bin/sh
# Execute live rv64 processor admission on QEMU's virt machine: the probe
# walks the device tree OpenSBI hands the boot hart, reduces the boot hart's
# riscv,isa-extensions and mmu-type to the production discovery-snapshot
# encoding, reads the SBI specification version and vlenb through the
# production entry-assembly primitives and runs the production admission
# decoder over the evidence. The CPU is max with Svade stated explicitly:
# max implements the accessed/dirty trap behavior but QEMU only emits the
# svade extension name in the tree when the property is on. The machine is
# the AIA one, so the IMSIC/APLIC topology half of the mandatory closure is
# live evidence too.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 processor admission: NOT RUN, no $qemu"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 30s "$qemu" \
  -machine virt,aia=aplic-imsic -cpu max,svade=on -accel tcg -smp 1 -m 128M \
  -nodefaults -nographic \
  -serial stdio -monitor none -kernel "$out/processor-admission-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu processor-admission probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-PROCESSOR-ADMISSION' "$out/qemu.log" >/dev/null

echo "rv64 processor admission: live tree evidence, mandatory closure, fail-closed refusal and cross-hart accumulation passed"
