#!/bin/sh
# Execute the rv64 memory routines (memcpy, memmove, memset, memcmp, bcmp)
# on QEMU, driven by Embedded Swift compiled as kernel code is.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../rv64-clang.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

"$clang" --target=riscv64-unknown-elf -march=rv64imac -mabi=lp64 -mno-relax \
  -c "$here/Boot.S" -o "$out/Boot.o"
# Assembled for the integer base alone: the routines may not rely on any
# extension beyond the landing-pad hint they name themselves.
"$clang" --target=riscv64-unknown-elf -march=rv64i -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -c \
  "$root/Sources/TarwinArchRv64Asm/Memory.S" -o "$out/Memory.o"
nice -n 10 swiftc -wmo -parse-as-library -target riscv64-none-none-eabi \
  -enable-experimental-feature Embedded -enable-experimental-feature Extern \
  -O -no-allocations -Xcc -mcmodel=medany -Xfrontend -disable-stack-protector \
  -module-name MemoryRoutinesProbe "$here/Probe.swift" -c -o "$out/Probe.o"

# The routines are leaves: they call nothing, so nothing else is needed to
# link an image that uses them.
if llvm-nm --undefined-only "$out/Memory.o" | grep . >&2; then
  echo "the memory routines reference another symbol" >&2
  exit 1
fi

# Each is a landing pad (kernel text runs with Zicfilp on).
for symbol in memcpy memmove memset memcmp bcmp; do
  # memcpy and bcmp share an address with memmove and memcmp, and a
  # disassembly labels an address once: find the instruction by address.
  address=$(llvm-nm "$out/Memory.o" | awk -v symbol="$symbol" '$3 == symbol { print $1 }' \
    | sed 's/^0*//')
  first=$(llvm-objdump -d --mattr=+experimental-zicfilp "$out/Memory.o" \
    | awk -v at="${address:-0}:" '$1 == at { print; exit }')
  printf '%s\n' "$first" | grep -Eq '[[:space:]](lpad[[:space:]]+0x0|auipc[[:space:]]+zero, 0x0)$' || {
    echo "$symbol lacks a landing pad" >&2
    exit 1
  }
  if [ $(( 0x${address:-0} % 4 )) -ne 0 ]; then
    echo "$symbol is not aligned as a landing pad must be" >&2
    exit 1
  fi
done
# None touches the stack, the link register (beyond the final ret), a
# callee-saved register or a floating-point register, and every load and
# store wider than a byte uses a multiple-of-eight displacement from a
# cursor the code has aligned.
if llvm-objdump -d --no-show-raw-insn -M no-aliases "$out/Memory.o" \
  | awk -F'\t' 'NF >= 3 && $2 != "jalr" { print $2 "\t" $3 }' \
  | grep -E '(^|[[:space:],(])(sp|gp|tp|ra|s[0-9]+|fp|f[tsa]?[0-9]+)([),]|$)' >&2; then
  echo "the memory routines use the stack, the link register or a saved register" >&2
  exit 1
fi
if llvm-objdump -d --no-show-raw-insn "$out/Memory.o" \
  | awk -F'\t' 'NF >= 3 && ($2 == "ld" || $2 == "sd") { print $3 }' \
  | grep -Ev ', -?0x[0-9a-f]*[08]\([a-z0-9]+\)$' >&2; then
  echo "a doubleword access has a displacement that is not a multiple of eight" >&2
  exit 1
fi
if llvm-objdump -d --no-show-raw-insn "$out/Memory.o" \
  | awk -F'\t' 'NF >= 3 { print $2 }' | grep -Ex 'l[hw]u?|s[hw]' >&2; then
  echo "the memory routines use a halfword or word access" >&2
  exit 1
fi

cat >"$out/layout.ld" <<'LAYOUT'
ENTRY(_start)
SECTIONS {
  . = 0x80200000;
  .text : { *(.text.boot) *(.text*) }
  .rodata : { *(.rodata*) *(.srodata*) }
  .data : { *(.data*) *(.sdata*) }
  .bss : { *(.sbss*) *(.bss*) *(COMMON) }
}
LAYOUT
ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/Probe.o" "$out/Memory.o" \
  -o "$out/memory-probe.elf"

set +e
timeout 300s qemu-system-riscv64 \
  -machine virt -cpu rv64 -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial stdio -monitor none -kernel "$out/memory-probe.elf" -icount shift=0 \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu memory-routines probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-MEMORY-ROUTINES' "$out/qemu.log" >/dev/null

echo "rv64 memory routines: copies, overlapping moves, fills and comparisons passed with floating point off"
