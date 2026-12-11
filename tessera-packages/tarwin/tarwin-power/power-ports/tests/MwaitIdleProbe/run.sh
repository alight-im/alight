#!/bin/sh
# Execute the x64 MONITOR/MWAIT power idle port on QEMU: admission and
# refusal decisions, a wake sent before the wait, MWAIT and
# processor-control port-read waits through the production `X64IdlePort`,
# and the idle entry path over a firmware state table, with the registers a
# caller holds kept across each wait. QEMU has no processor-control port
# that stops the CPU, so the quiet-port reads prove the production entry,
# settle-read, interrupt-pending and buffer-overwrite behavior around that
# stop rather than the stop itself.
#
# A host CPU that has MONITOR, under hardware virtualization with the
# instructions passed through (`-overcommit cpu-pm=on`), runs the port with
# MWAIT's held-pending interrupt delivery. QEMU's own emulation enumerates
# that extension but raises #GP for it, so there the same port runs with
# the taken-interrupt delivery the processor really executes. The emulation
# needs a QEMU with an x2APIC (8.2 or later); `X64_QEMU` names one where
# the default is older. Without either the probe reports that it did not
# run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 MWAIT idle port: NOT RUN, $qemu is not installed"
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
  -kernel "$out/mwait-idle-probe.elf" $held \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :
if [ "$status" -ne 33 ]; then
  echo "qemu MWAIT idle-port probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'X64-MWAIT-IDLE-PORT-ABSENT' "$out/uart" >/dev/null; then
  echo "x64 MWAIT idle port: NOT RUN, $("$qemu" --version | head -n 1) has no processor model with MONITOR and an x2APIC; set X64_QEMU to one that does (8.2 or later)"
  exit 0
fi
grep -Fx 'X64-MWAIT-IDLE-PORT' "$out/uart" >/dev/null

if [ -n "$held" ]; then
  echo "x64 MWAIT idle port: admission, early wake, taken and held-pending waits, port-read entry and the entry path passed"
else
  echo "x64 MWAIT idle port: admission, early wake, taken-interrupt waits, port-read entry and the entry path passed; held-pending delivery NOT RUN (no host CPU with MONITOR)"
fi
