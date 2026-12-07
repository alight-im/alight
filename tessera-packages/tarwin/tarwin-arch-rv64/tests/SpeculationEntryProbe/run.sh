#!/bin/sh
# Execute the rv64 user-to-kernel speculation mitigation of the real entry
# object on a hart with Zicfilp and Zicfiss. The probe enters from user mode
# under no overwrite, branch-history overwrites of two depths, return-stack
# overwrites of two depths and the combined form; retired-instruction deltas
# prove that each control word performs exactly its stated iteration count.
# Firmware.S is shared with ControlFlowProbe: it is the platform firmware
# contract, not part of the measured kernel object.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../rv64-clang.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}
cpu=rv64,smstateen=on,v=on,zicfilp=on,zicfiss=on,zimop=on,zcmop=on

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 speculation entry: NOT RUN, no $qemu"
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
  echo "rv64 speculation entry: NOT RUN, $("$qemu" --version | head -n 1) has no Smstateen, Zicfilp and Zicfiss; set RV64_QEMU to one that does (9.2 or later)"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

for source in \
  "$root/tests/ControlFlowProbe/Firmware.S" \
  "$here/Boot.S" \
  "$root/Sources/TarwinArchRv64Asm/Entry.S"; do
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
  -o "$out/speculation-entry-probe.elf"

set +e
timeout 20s "$qemu" \
  -machine virt -cpu "$cpu" -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial stdio -monitor none -bios none -icount shift=0 \
  -kernel "$out/speculation-entry-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu speculation-entry probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-SPECULATION-ENTRY-EXACT' "$out/qemu.log" >/dev/null
if grep -Fq 'RV64-SPECULATION-ENTRY-FAIL' "$out/qemu.log"; then
  echo "rv64 speculation-entry probe reported failure" >&2
  exit 1
fi

echo "rv64 speculation entry: user-to-kernel branch-history and return-stack overwrite iteration counts passed"
