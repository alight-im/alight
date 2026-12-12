#!/bin/sh
# Execute TarwinPowerPorts' x64 terminal-power port on QEMU's q35 ACPI
# machine three times. Two boots end through the machine's legacy PM1 S5
# control write, one in ACPI's word access form and one in its byte access
# form, and the third ends through its FADT reset-register write. Before any
# point-of-no-return write, each boot proves absent mechanisms are pre-effect
# false answers, malformed firmware evidence is refused and the port's
# memory-mapped access forms perform exact validated MMIO in passive probe
# memory, including the legacy sleeping-state port's exact preparation,
# entry, readback and clear bytes in word and byte form, the runtime
# fixed-event port's exact programming and dispatch bytes, the hardware-reduced
# sleeping-state port's exact bytes in memory and through the scratch
# registers of the machine's two serial ports, and no-store refusal when a
# five-level-only canonical address is offered as the kernel mapping on this
# four-level machine. The serial scratch registers are plain byte
# stores: they evidence the production system-I/O access path, not ACPI
# sleeping-state hardware.
#
# Successful terminal evidence is QEMU powering off or resetting. Because
# `-no-reboot` turns reset into QEMU termination, every successful run exits
# normally. A returned probe uses isa-debug-exit and is failure. `X64_QEMU`
# names the emulator, `X64_SYSTEM_POWER_ACCEL` its accelerator and
# `X64_SYSTEM_POWER_CPU` its processor model.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 system power port: NOT RUN, $qemu is not installed"
  exit 0
fi
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

cpu=${X64_SYSTEM_POWER_CPU:-qemu64}
accel=${X64_SYSTEM_POWER_ACCEL:-tcg}
run_probe() { # image, log name, label
  set +e
  timeout 120s "$qemu" \
    -accel "$accel" -cpu "$cpu" -smp 1 -m 128 -display none -nodefaults \
    -monitor none -no-reboot -machine q35 \
    -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
    -serial "file:$out/$2.serial" \
    -serial null \
    -kernel "$1" \
    >"$out/$2.qemu" 2>&1
  status=$?
  set -e
  cat "$out/$2.qemu"
  cat "$out/$2.serial" 2>/dev/null || :
  if [ "$status" -ne 0 ]; then
    echo "qemu x64 system-power probe ($3) exited with status $status" >&2
    exit 1
  fi
  if grep -Eq 'FAIL|X64-SYSTEM-POWER-RETURNED' "$out/$2.serial" 2>/dev/null; then
    echo "qemu x64 system-power probe ($3) returned after terminal evidence" >&2
    exit 1
  fi
}

run_probe "$out/x64-system-power-off-probe.elf" poweroff power-off-word
run_probe "$out/x64-system-power-off-byte-probe.elf" poweroff-byte power-off-byte
run_probe "$out/x64-system-power-restart-probe.elf" restart restart

echo "x64 system power port: ACPI pre-effect validation, memory-mapped terminal, legacy/hardware-reduced sleep and fixed-event access, exact q35 byte/word S5 and reset writes and terminal machine effect passed"
