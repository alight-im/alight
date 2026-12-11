#!/bin/sh
# Execute the rv64 hard-lockup and performance-session counter machines
# live: the package's Swift, compiled as kernel code is, discovers, programs,
# starts, claims, stops, re-arms, releases and disarms hardware performance
# counters through the SBI PMU extension, and their overflow reaches the
# supervisor as the shared local counter-overflow interrupt. The probe's own
# machine-mode firmware
# (Monitor.S, Monitor.swift) answers the SBI calls over the hart's real
# machine counter registers; the overflow, scountovf and LCOFIP are the
# hardware's. The profiling half also exercises ownership attribution,
# interrupt-time frame-pointer sample capture and the stop, shared
# acknowledge and restart ordering of the CPU-local overflow router in
# `PerformanceOverflowRouter.swift`. The hart must implement the counters and
# Sscofpmf, which QEMU
# has from 8.1; the counter width must admit the probe's period. RV64_QEMU
# names the emulator to use (default: qemu-system-riscv64 on PATH); one
# without the counters cannot run any of this, which is reported as not
# run and is not a pass.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 hard lockup: NOT RUN, no $qemu"
  exit 0
fi
if ! "$qemu" -machine spike -cpu rv64,sscofpmf=on -accel tcg -nodefaults -nographic \
  -monitor none -serial none -bios none -S </dev/null >/dev/null 2>&1 &
then :; fi
probe=$!
sleep 1
if kill -0 "$probe" 2>/dev/null; then
  kill "$probe" 2>/dev/null || true
  wait "$probe" 2>/dev/null || true
else
  wait "$probe" 2>/dev/null || true
  echo "rv64 hard lockup: NOT RUN, $("$qemu" --version | head -n 1) has no hart with performance counters and Sscofpmf; set RV64_QEMU to one that does (8.1 or later)"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 300s "$qemu" \
  -machine spike -cpu rv64,sscofpmf=on -accel tcg -smp 1 -m 256M -nodefaults -nographic \
  -serial stdio -monitor none -bios "$out/hard-lockup-monitor.elf" \
  -kernel "$out/hard-lockup-probe.elf" >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu hard-lockup probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-HARD-LOCKUP' "$out/qemu.log" >/dev/null

echo "rv64 hard lockup and profiling counters: discovery, shared overflow interrupts, claim ordering, profiling restart, re-arm, release and disarm passed"
