#!/bin/sh
# Execute Tarwin's x64 idle waits without a wake word and its system I/O
# ports on QEMU: port reads and writes of each width, the halt wait's
# refusal, halts that the local APIC timer ends, a halt entered with the
# interrupt pending, a trap that arrives exactly on the wait instruction,
# and the port wait's contract, with the registers a caller holds kept
# across each.
#
# The local APIC timer in x2APIC mode ends the waits. Hardware
# virtualization has one; QEMU's own emulation has from 8.2 on (`X64_QEMU`
# names such a QEMU where the default is older, and `X64_IDLE_ACCEL=tcg`
# chooses the emulation where both are there). The emulation also has
# MONITOR, so there the probe steps the MWAIT that takes its interrupt as
# well as the HLT; a host CPU without MONITOR steps the HLT alone. Without
# either the probe reports that it did not run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 idle waits: NOT RUN, $qemu is not installed"
  exit 0
fi
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

if [ -w /dev/kvm ] && [ "${X64_IDLE_ACCEL:-kvm}" = kvm ]; then
  accel="-accel kvm -cpu host"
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
  -kernel "$out/idle-wait-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :
if [ "$status" -ne 33 ]; then
  echo "qemu idle-wait probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'X64-IDLE-WAIT-ABSENT' "$out/uart" >/dev/null; then
  echo "x64 idle waits: NOT RUN, $("$qemu" --version | head -n 1) has no processor model with an x2APIC; set X64_QEMU to one that does (8.2 or later)"
  exit 0
fi
grep -Fx 'X64-IDLE-WAIT' "$out/uart" >/dev/null

if grep -Fx 'X64-IDLE-WAIT-MONITOR-STEP' "$out/uart" >/dev/null; then
  echo "x64 idle waits: ports, halt waits, the trap on HLT and on MWAIT, and the port wait's contract passed; no processor idle port stopped the CPU (QEMU has none)"
else
  echo "x64 idle waits: ports, halt waits, the trap on HLT and the port wait's contract passed; the trap on MWAIT NOT RUN (no MONITOR on this CPU); no processor idle port stopped the CPU (QEMU has none)"
fi
