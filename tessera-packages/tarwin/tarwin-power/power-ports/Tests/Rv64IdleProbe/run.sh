#!/bin/sh
# Execute TarwinPowerPorts' rv64 idle port on QEMU: the architectural wait,
# SBI hart_suspend retentive and non-retentive states through `RvIdlePort`,
# admission refusal for states the port does not have, reserved-parameter
# rejection before firmware, firmware-error rejection after it, and full
# register restoration after a state that really loses the hart. The
# machine-mode firmware stand-in and bare-metal boot harness are the
# architecture package's firmware-idle ones; Probe.swift is the power port's.
#
# The hart must have what the suspend block holds and what the kernel runs
# with: the Sstc timer comparator, an AIA interrupt file, the hypervisor
# extension, landing pads and shadow stacks. QEMU has all of them from 9.2.
# RV64_QEMU names the emulator to use; EMBEDDED_SWIFTC names the swift.org
# toolchain compiler when the `swiftc` on PATH cannot build freestanding
# Embedded Swift. Without QEMU or such a hart the probe reports that it did
# not run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}
machine=virt,aia=aplic-imsic
cpu=rv64,h=on,v=on,sstc=on,smaia=on,ssaia=on,zicfilp=on,zicfiss=on,zimop=on,zcmop=on

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 power idle: NOT RUN, no $qemu"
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
  echo "rv64 power idle: NOT RUN, $("$qemu" --version | head -n 1) has no hart with Sstc, AIA, Zicfilp and Zicfiss; set RV64_QEMU to one that does (9.2 or later)"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 60s "$qemu" \
  -machine "$machine" -cpu "$cpu" -accel tcg -smp 1 -m 256M -nodefaults -nographic \
  -serial stdio -monitor none -icount shift=0 \
  -bios "$out/firmware.elf" -kernel "$out/rv64-idle-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu rv64 power idle probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-POWER-IDLE' "$out/qemu.log" >/dev/null

echo "rv64 power idle: WFI, SBI hart_suspend admission, context loss and restoration passed"
