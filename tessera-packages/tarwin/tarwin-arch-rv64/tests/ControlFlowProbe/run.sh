#!/bin/sh
# Execute rv64 control-flow integrity (Zicfilp landing pads, Zicfiss shadow
# stacks) on a hart that implements them: the real kernel entry, the
# observation of what is in force, both kinds of violation, shadow-stack
# pages under Sv48 and the context switch, including exact live vector
# state across 2,048 real hardware switches. See Boot.S and Firmware.S.
#
# QEMU has these extensions from 9.2. RV64_QEMU names the emulator to use
# (default: qemu-system-riscv64 on PATH); one without them cannot run any of
# this, which is reported as not run and is not a pass.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../rv64-clang.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}
cpu=rv64,smstateen=on,v=on,vlen=128,zicfilp=on,zicfiss=on,zimop=on,zcmop=on

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 control-flow integrity: NOT RUN, no $qemu"
  exit 0
fi
if ! "$qemu" -machine virt -cpu "$cpu" -accel tcg -nodefaults -nographic \
  -monitor none -serial none -bios none -S </dev/null >/dev/null 2>&1 &
then :; fi
probe=$!
sleep 1
if kill -0 "$probe" 2>/dev/null; then
  kill "$probe" 2>/dev/null || true
  wait "$probe" 2>/dev/null || true
else
  wait "$probe" 2>/dev/null || true
  echo "rv64 control-flow integrity: NOT RUN, $("$qemu" --version | head -n 1) lacks Smstateen, VLEN=128 vectors, Zicfilp or Zicfiss; set RV64_QEMU to one that has them (9.2 or later)"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

for source in "$here/Firmware.S" "$here/Boot.S" "$root/Sources/TarwinArchRv64Asm/Entry.S"; do
  "$clang" --target=riscv64-unknown-elf -march=rv64imafdc -mabi=lp64 -mno-relax \
    -menable-experimental-extensions -c "$source" \
    -o "$out/$(basename "$source" .S).o"
done
cat >"$out/layout.ld" <<'LAYOUT'
ENTRY(_start)
SECTIONS {
  . = 0x80000000;
  .text : { *(.text.firmware) *(.text.boot) *(.text*) }
  .rodata : { *(.rodata*) }
  .data : { *(.data*) }
  .bss : { *(.bss*) *(COMMON) }
}
LAYOUT
ld.lld -T "$out/layout.ld" "$out/Firmware.o" "$out/Boot.o" "$out/Entry.o" \
  -o "$out/control-flow-probe.elf"

set +e
timeout 20s "$qemu" \
  -machine virt -cpu "$cpu" -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial stdio -monitor none -bios none -icount shift=0 \
  -kernel "$out/control-flow-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu control-flow probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-CONTROL-FLOW-INTEGRITY' "$out/qemu.log" >/dev/null

echo "rv64 control-flow integrity: firmware request, landing pads, shadow stacks, shadow pages, exact floating-point/vector copies and vector state across the checked context switch passed"
