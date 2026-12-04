#!/bin/sh
# Execute Tarwin's x64 machine-check path (section 18.5) on QEMU: enabling
# the banks and the exception, a corrected memory error read by the poll,
# and three machine checks taken on vector 18 through the package's
# exception path: an uncorrected error the scrubber found, damaged data the
# interrupted program used, and a corrupt processor context.
#
# QEMU's monitor injects each error (`mce`) when the probe announces the
# stage that waits for it. The processor model is QEMU's own with Intel's
# vendor string, whose machine-check banks report software error recovery;
# a QEMU whose model does not makes the probe report that it did not run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 machine checks: NOT RUN, $qemu is not installed"
  exit 0
fi
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"
: >"$out/uart"

# Status words: VAL, UC, EN, MISCV and ADDRV with, in turn, a corrected
# memory-controller read error; S and a memory scrubbing error; S, AR and a
# data load error; PCC with no address. Global status: MCIP with RIPV, with
# RIPV and EIPV, alone. The miscellaneous word says the address is a
# physical one, exact to the byte.
inject() { # stage, bank status, global status, address, miscellaneous
  tries=0
  until grep -Fx "X64-MACHINE-CHECK-STAGE-$1" "$out/uart" >/dev/null; do
    tries=$((tries + 1))
    if [ "$tries" -gt 600 ] || grep -E '^(FAIL|TRAP|X64-MACHINE-CHECK-ABSENT)' "$out/uart" >/dev/null
    then return 0; fi
    sleep 0.1
  done
  echo "mce 0 3 $2 $3 $4 $5"
}
feed() {
  inject 1 0x9c00000000000090 0 0x12345678 0x80
  inject 2 0xbd000000000000c0 5 0x12345678 0x80
  inject 3 0xbd80000000000134 7 0x12345678 0x80
  inject 4 0xb200000000000005 4 0 0
  # The monitor stays open until the probe has reported.
  tries=0
  until grep -E '^(FAIL|TRAP|X64-MACHINE-CHECK(-ABSENT)?$)' "$out/uart" >/dev/null; do
    tries=$((tries + 1))
    [ "$tries" -le 600 ] || break
    sleep 0.1
  done
}

set +e
feed | timeout 180s "$qemu" \
  -accel tcg -cpu max,vendor=GenuineIntel -smp 1 -m 256 -display none -nodefaults \
  -monitor stdio -no-reboot -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/machine-check-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/uart" 2>/dev/null || :
if [ "$status" -ne 33 ]; then
  cat "$out/qemu.log"
  echo "qemu machine-check probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'X64-MACHINE-CHECK-ABSENT' "$out/uart" >/dev/null; then
  echo "x64 machine checks: NOT RUN, $("$qemu" --version | head -n 1) has no Intel processor model with machine-check software error recovery"
  exit 0
fi
grep -Fx 'X64-MACHINE-CHECK' "$out/uart" >/dev/null
echo "x64 machine checks: enabling, a polled corrected memory error, and machine checks for a scrubbed page, consumed data and a corrupt processor context passed"
