#!/bin/sh
# Execute TarwinPowerPorts' rv64 performance port on QEMU: SBI CPPC probes
# bound register widths, a valid request reaches maximum before desired,
# over-wide requests never reach firmware, a desired-register refusal follows
# the maximum write, a maximum-register refusal suppresses the desired write,
# and the working target still requests after those refusals. The machine-mode
# firmware stand-in is this directory's CPPC machine; the bare-metal boot
# harness is the architecture package's firmware-idle one; Probe.swift is the
# power port's.
#
# The hart must have what the boot harness runs with: landing pads and
# shadow stacks. QEMU has them from 9.2. RV64_QEMU names the emulator to
# use; EMBEDDED_SWIFTC names the swift.org toolchain compiler when the
# `swiftc` on PATH cannot build freestanding Embedded Swift. Without QEMU
# or such a hart the probe reports that it did not run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}
machine=virt,aia=aplic-imsic
cpu=rv64,h=on,v=on,sstc=on,smaia=on,ssaia=on,zicfilp=on,zicfiss=on,zimop=on,zcmop=on

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 power performance: NOT RUN, no $qemu"
  exit 0
fi
if ! "$qemu" -machine "$machine" -cpu "$cpu" -accel tcg -nodefaults -nographic \
  -monitor none -serial none -bios none -S </dev/null >/dev/null 2>&1 &
then :; fi
probe=$!
sleep 1
if kill -0 "$probe" 2>/dev/null; then
  kill "$probe" 2>/dev/null || true
  wait "$probe" 2>/dev/null || true
else
  wait "$probe" 2>/dev/null || true
  echo "rv64 power performance: NOT RUN, $("$qemu" --version | head -n 1) has no hart with Zicfilp and Zicfiss; set RV64_QEMU to one that does (9.2 or later)"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 60s "$qemu" \
  -machine "$machine" -cpu "$cpu" -accel tcg -smp 1 -m 256M -nodefaults -nographic \
  -serial stdio -monitor none -icount shift=0 \
  -bios "$out/firmware.elf" -kernel "$out/rv64-performance-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu rv64 power performance probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-POWER-PERF' "$out/qemu.log" >/dev/null

echo "rv64 power performance: SBI CPPC probing, write order, width refusal and firmware refusal passed"
