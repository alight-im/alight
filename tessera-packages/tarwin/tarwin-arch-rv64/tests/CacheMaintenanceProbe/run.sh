#!/bin/sh
# Execute the real rv64 Zicbom cache-block maintenance primitives on
# QEMU/OpenSBI. The probe runs clean, flush and deterministic clean-then-
# invalidate spans over three blocks bounded by guard blocks and proves the
# architectural memory contents remain exact while no operation traps.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../rv64-clang.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}
cpu=rv64,zicbom=on
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 cache maintenance: NOT RUN, no $qemu"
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
  echo "rv64 cache maintenance: NOT RUN, $("$qemu" --version | head -n 1) has no Zicbom; set RV64_QEMU to one that does"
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
  -o "$out/cache-maintenance-probe.elf"

set +e
timeout 10s "$qemu" \
  -machine virt -cpu "$cpu" -accel tcg -smp 1 -m 128M \
  -nodefaults -nographic -serial stdio -monitor none \
  -kernel "$out/cache-maintenance-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu cache-maintenance probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-CACHE-MAINTENANCE' "$out/qemu.log" >/dev/null
if grep -Fq 'RV64-CACHE-MAINTENANCE-FAIL' "$out/qemu.log"; then
  echo "rv64 cache-maintenance probe reported failure" >&2
  exit 1
fi

echo "rv64 cache maintenance: clean, flush and deterministic invalidation spans passed on QEMU"
