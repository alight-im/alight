#!/bin/sh
# Execute the exact rv64 Zkr seed-CSR primitive on QEMU. The harness is the
# machine-mode firmware (QEMU virt with no BIOS enters the kernel in machine
# mode): it grants supervisor seed access in mseccfg and implements the one
# shutdown ecall, so the run proves the primitive on any QEMU with Zkr rather
# than depending on whether one OpenSBI build delegates it. The run proves
# bounded WAIT/BIST polling, four ES16
# samples, malformed/dead decoding boundaries visible at the raw interface,
# and the architectural refusal of a read-only access. RV64_QEMU names the
# emulator; one without Zkr reports NOT RUN rather than passing.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../rv64-clang.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}
cpu=rv64,zkr=on,smepmp=on

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 hardware entropy: NOT RUN, no $qemu"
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
  echo "rv64 hardware entropy: NOT RUN, $("$qemu" --version | head -n 1) has no Zkr with ratified Smepmp access control; set RV64_QEMU to one that does"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

"$clang" --target=riscv64-unknown-elf -march=rv64imafdc -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -c "$here/Boot.S" -o "$out/Boot.o"
"$clang" --target=riscv64-unknown-elf -march=rv64imafdc -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -c \
  "$root/Sources/TarwinArchRv64Asm/Entry.S" -o "$out/Entry.o"
cat >"$out/layout.ld" <<'LAYOUT'
ENTRY(_start)
SECTIONS {
  . = 0x80000000;
  .text : { *(.text.boot) *(.text*) }
  .rodata : { *(.rodata*) }
  .data : { *(.data*) }
  .bss : { *(.bss*) *(COMMON) }
}
LAYOUT
ld.lld -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" \
  -o "$out/entropy-probe.elf"

set +e
timeout 20s "$qemu" \
  -machine virt -cpu "$cpu" -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial stdio -monitor none -bios none -kernel "$out/entropy-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu entropy probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-HARDWARE-ENTROPY' "$out/qemu.log" >/dev/null
if grep -Fq 'RV64-ENTROPY-FAIL' "$out/qemu.log"; then
  echo "rv64 entropy probe reported failure" >&2
  exit 1
fi

echo "rv64 hardware entropy: delegated Zkr seed primitive and read-only refusal passed"
