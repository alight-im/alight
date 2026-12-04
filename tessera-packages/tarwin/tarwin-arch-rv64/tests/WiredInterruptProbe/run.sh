#!/bin/sh
# Execute the rv64 wired-interrupt path on QEMU's virt machine with its
# Advanced Interrupt Architecture devices: an edge source injected at the
# supervisor interrupt domain and the real-time clock's level line, wired
# through the machine domain and delegated by firmware, are delivered as
# messages to the hart's real supervisor interrupt file, arrive through the
# package's production trap entry and are claimed through the production
# stopei primitive, with exact genmsi synchronization, priority-order,
# threshold and enable-bit behavior. A contiguous multi-vector device MSI run
# also writes the exact address/data pairs serialized by RvIMSICDeviceMSI into
# that file and proves their architectural claim order. See Firmware.S,
# Boot.S and Probe.swift.
#
# The hart must implement the AIA state-enables, which QEMU has when the
# CPU is asked for them; the machine's interrupt controller and interrupt
# files are the emulator's own. RV64_QEMU names the emulator to use
# (default: qemu-system-riscv64 on PATH); one whose virt machine has no
# aia=aplic-imsic cannot run any of this, which is reported as not run and
# is not a pass.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 wired interrupt: NOT RUN, no $qemu"
  exit 0
fi
if ! "$qemu" -machine virt,aia=aplic-imsic -cpu rv64,smstateen=on -accel tcg \
  -nodefaults -nographic -monitor none -serial none -bios none -S \
  </dev/null >/dev/null 2>&1 &
then :; fi
probe=$!
sleep 1
if kill -0 "$probe" 2>/dev/null; then
  kill "$probe" 2>/dev/null || true
  wait "$probe" 2>/dev/null || true
else
  wait "$probe" 2>/dev/null || true
  echo "rv64 wired interrupt: NOT RUN, $("$qemu" --version | head -n 1) has no aia=aplic-imsic virt machine; set RV64_QEMU to one that does"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 60s "$qemu" \
  -machine virt,aia=aplic-imsic -cpu rv64,smstateen=on -accel tcg -smp 1 -m 128M \
  -nodefaults -nographic -serial stdio -monitor none \
  -bios "$out/wired-interrupt-firmware.elf" \
  -kernel "$out/wired-interrupt-probe.elf" >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu wired-interrupt probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-WIRED-INTERRUPT' "$out/qemu.log" >/dev/null
if grep -Fq 'FAIL ' "$out/qemu.log"; then
  echo "rv64 wired-interrupt probe reported failure" >&2
  exit 1
fi

echo "rv64 wired interrupt: genmsi synchronization, edge injection, priority order, threshold, enable masking, device MSI serialization and the real-time-clock wire passed"
