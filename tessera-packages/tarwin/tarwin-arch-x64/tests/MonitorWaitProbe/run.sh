#!/bin/sh
# Execute Tarwin's x64 MONITOR/MWAIT idle entry on QEMU: refusals, a wake
# sent before the wait, and waits that the local APIC timer ends, with the
# registers a caller holds kept across each.
#
# Two processor models can run it. A host CPU that has MONITOR, under
# hardware virtualization with the instructions passed through
# (`-overcommit cpu-pm=on`), runs every wait, including the ones that hold
# the interrupt pending with interrupts masked (MWAIT's ECX bit 0). QEMU's
# own emulation enumerates that extension but raises #GP for it, so there
# the probe runs only the waits that take the interrupt. The emulation
# needs a QEMU with an x2APIC (8.2 or later); `X64_QEMU` names one where the
# default is older. Without either the probe reports that it did not run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 MONITOR/MWAIT idle: NOT RUN, $qemu is not installed"
  exit 0
fi
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

held=
if [ -w /dev/kvm ] && grep -qw monitor /proc/cpuinfo 2>/dev/null; then
  accel="-accel kvm -cpu host -overcommit cpu-pm=on"
  held="-append held-pending"
else
  accel="-accel tcg -cpu max,+monitor"
fi

set +e
# shellcheck disable=SC2086
timeout 180s "$qemu" \
  $accel -smp 1 -m 256 -display none -nodefaults \
  -monitor none -no-reboot -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/monitor-wait-probe.elf" $held \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :
if [ "$status" -ne 33 ]; then
  echo "qemu MONITOR/MWAIT probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'X64-MONITOR-WAIT-ABSENT' "$out/uart" >/dev/null; then
  echo "x64 MONITOR/MWAIT idle: NOT RUN, $("$qemu" --version | head -n 1) has no processor model with MONITOR and an x2APIC; set X64_QEMU to one that does (8.2 or later)"
  exit 0
fi
grep -Fx 'X64-MONITOR-WAIT' "$out/uart" >/dev/null

if [ -n "$held" ]; then
  echo "x64 MONITOR/MWAIT idle: refusals, early wake, waits taking the interrupt and waits holding it pending passed"
else
  echo "x64 MONITOR/MWAIT idle: refusals, early wake and waits taking the interrupt passed; waits holding the interrupt pending NOT RUN (no host CPU with MONITOR)"
fi
