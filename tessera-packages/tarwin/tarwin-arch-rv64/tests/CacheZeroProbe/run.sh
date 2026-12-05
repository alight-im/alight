#!/bin/sh
# Execute the real rv64 Zicboz cache-block zero primitive on QEMU/OpenSBI.
# The probe gives the production span loop three complete blocks bounded by
# nonzero guard blocks and proves both exact zeroing and exact block span
# ownership from memory contents after the call.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../rv64-clang.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 cache-block zero: NOT RUN, no $qemu"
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
  -o "$out/cache-zero-probe.elf"

set +e
timeout 10s "$qemu" \
  -machine virt -cpu rv64,zicboz=on -accel tcg -smp 1 -m 128M \
  -nodefaults -nographic -serial stdio -monitor none \
  -kernel "$out/cache-zero-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu cache-zero probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-CACHE-ZERO' "$out/qemu.log" >/dev/null
if grep -Fq 'RV64-CACHE-ZERO-FAIL' "$out/qemu.log"; then
  echo "rv64 cache-zero probe reported failure" >&2
  exit 1
fi

echo "rv64 cache-block zero: exact three-block span zeroing passed on QEMU"
