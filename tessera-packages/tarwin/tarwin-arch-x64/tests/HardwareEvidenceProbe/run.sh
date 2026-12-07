#!/bin/sh
# Execute Tarwin's x64 hardware access/dirty translation-evidence measurement
# on QEMU. The measured path is the production leaf validation, access
# clearing, dirty write-update oracle and rearm primitives running against a
# live 2 MiB large leaf of the harness's own stage-one table and a 4 KiB base
# leaf the probe publishes beneath it: the machine's walker
# must set access on a read, dirty exactly as the oracle computes on a write,
# and dirty again after a re-armed epoch. A processor model that cannot
# enumerate its physical width reports NOT RUN rather than failing.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 hardware evidence: NOT RUN, $qemu is not installed"
  exit 0
fi
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

if [ -w /dev/kvm ]; then
  accel="-accel kvm -cpu host"
else
  accel="-accel tcg -cpu max"
fi

set +e
# shellcheck disable=SC2086
timeout 180s "$qemu" \
  $accel -smp 1 -m 256 -display none -nodefaults \
  -monitor none -no-reboot -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/hardware-evidence-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :
if [ "$status" -ne 33 ]; then
  echo "qemu hardware-evidence probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'X64-HARDWARE-EVIDENCE-ABSENT' "$out/uart" >/dev/null; then
  echo "x64 hardware evidence: NOT RUN, $("$qemu" --version | head -n 1) cannot enumerate its physical-address width"
  exit 0
fi
grep -Fx 'X64-HARDWARE-EVIDENCE' "$out/uart" >/dev/null

echo "x64 hardware evidence: walker access and dirty updates match the production oracles exactly"
