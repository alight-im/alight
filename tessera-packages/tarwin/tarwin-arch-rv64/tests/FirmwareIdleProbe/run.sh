#!/bin/sh
# Execute the rv64 firmware idle entry (SBI HSM hart_suspend) against
# firmware whose non-retentive state loses the hart: see Firmware.S, Boot.S
# and Probe.swift. The package's Swift runs compiled as kernel code is.
#
# The hart must have what the suspend block holds and what the kernel runs
# with: the Sstc timer comparator, an AIA interrupt file, the hypervisor
# extension, landing pads and shadow stacks. QEMU has all of them from 9.2.
# The CPU is explicitly asked for Smstateen because the production entry owns
# the supervisor state-enable boundary. RV64_QEMU names the emulator to use
# (default: qemu-system-riscv64 on PATH); one without them cannot run any of
# this, which is reported as not run and is not a pass.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}
machine=virt,aia=aplic-imsic
cpu=rv64,smstateen=on,h=on,v=on,sstc=on,smaia=on,ssaia=on,zicfilp=on,zicfiss=on,zimop=on,zcmop=on

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 firmware idle: NOT RUN, no $qemu"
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
  echo "rv64 firmware idle: NOT RUN, $("$qemu" --version | head -n 1) has no hart with Smstateen, H, Sstc, AIA, Zicfilp and Zicfiss; set RV64_QEMU to one that does (9.2 or later)"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 60s "$qemu" \
  -machine "$machine" -cpu "$cpu" -accel tcg -smp 1 -m 256M -nodefaults -nographic \
  -serial stdio -monitor none -icount shift=0 \
  -bios "$out/firmware.elf" -kernel "$out/firmware-idle-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu firmware-idle probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-FIRMWARE-IDLE' "$out/qemu.log" >/dev/null

echo "rv64 firmware idle: retentive states, non-retentive suspend with full register restore, early wake, firmware errors and refusals passed"
