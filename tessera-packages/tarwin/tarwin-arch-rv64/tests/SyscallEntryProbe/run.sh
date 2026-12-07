#!/bin/sh
# Exercise the rv64 system-call boundary contract through the real entry
# object on a hart with Zicfilp and Zicfiss: four consecutive user ecalls
# with a complete integer evidence file each, the composition's fold,
# complement and unknown-selector answers returning through frame a0...a3 as
# status, detail and both value words, and exact floating-point and vector
# state preservation across every crossing.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../rv64-clang.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}
cpu=rv64,smstateen=on,v=on,zicfilp=on,zicfiss=on,zimop=on,zcmop=on

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 syscall entry: NOT RUN, no $qemu"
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
  echo "rv64 syscall entry: NOT RUN, $("$qemu" --version | head -n 1) has no Smstateen, Zicfilp and Zicfiss; set RV64_QEMU to one that does (9.2 or later)"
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
  -o "$out/syscall-entry-probe.elf"

set +e
timeout 10s "$qemu" \
  -machine virt -cpu "$cpu" -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial stdio -monitor none -bios none \
  -kernel "$out/syscall-entry-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu syscall-entry probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-SYSCALL-ENTRY-EXACT' "$out/qemu.log" >/dev/null
if grep -Fq 'RV64-SYSCALL-ENTRY-FAIL' "$out/qemu.log"; then
  echo "rv64 syscall-entry probe reported failure" >&2
  exit 1
fi

echo "rv64 syscall entry: four-call boundary contract, argument capture, four-register result return and exact state preservation passed"
