#!/bin/sh
# Execute the real rv64 SBI system-reset boundary on QEMU/OpenSBI. The
# production presence probe must see SRST and the production terminal ECALL
# sequence must end the machine: because an accepted reset never returns,
# the pass marker printed immediately before the call plus QEMU's clean exit
# is the positive evidence.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../rv64-clang.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 system reset: NOT RUN, no $qemu"
  exit 0
fi

"$clang" --target=riscv64-unknown-elf -march=rv64imac -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -c "$here/Boot.S" -o "$out/Boot.o"
"$clang" --target=riscv64-unknown-elf -march=rv64imac -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -c \
  "$root/Sources/TarwinArchRv64Asm/Entry.S" -o "$out/Entry.o"

cat >"$out/layout.ld" <<'LAYOUT'
ENTRY(_start)
SECTIONS {
  . = 0x80200000;
  .text : { *(.text.boot) *(.text*) }
  .rodata : { *(.rodata*) }
  .data : { *(.data*) }
  .bss : { *(.bss*) *(COMMON) }
}
LAYOUT
ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" \
  -o "$out/system-reset-probe.elf"

set +e
timeout 10s "$qemu" \
  -machine virt -cpu rv64 -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial stdio -monitor none -kernel "$out/system-reset-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu system-reset probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-SYSTEM-RESET' "$out/qemu.log" >/dev/null
if grep -Fq 'RV64-SYSTEM-RESET-FAIL' "$out/qemu.log"; then
  echo "rv64 system-reset probe reported failure" >&2
  exit 1
fi

echo "rv64 system reset: SRST discovery and terminal shutdown ECALL passed"
