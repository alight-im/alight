#!/bin/sh
# Execute the real rv64 kernel-trap object on QEMU. The harness owns only the
# boot/per-CPU composition; measured trap entry, nesting, frame restoration
# and SRET behavior come from Entry.S.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../rv64-clang.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

"$clang" --target=riscv64-unknown-elf -march=rv64imafdc \
  -menable-experimental-extensions -c "$here/Boot.S" -o "$out/Boot.o"
"$clang" --target=riscv64-unknown-elf -march=rv64imafdc \
  -menable-experimental-extensions -c \
  "$root/Sources/TarwinArchRv64Asm/Entry.S" -o "$out/Entry.o"

cat >"$out/layout.ld" <<'LD'
ENTRY(_start)
SECTIONS {
  . = 0x80200000;
  .text : { *(.text.boot) *(.text*) }
  .rodata : { *(.rodata*) }
  .data : { *(.data*) }
  .bss : { *(.bss*) *(COMMON) }
}
LD

ld.lld -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/exception-probe.elf"

set +e
timeout 10s qemu-system-riscv64 \
  -machine virt -cpu rv64 -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial stdio -monitor none -kernel "$out/exception-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu exception-vector probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-EXCEPTION-VECTOR-NESTED' "$out/qemu.log" >/dev/null
if grep -Fq 'RV64-EXCEPTION-VECTOR-FAILED' "$out/qemu.log"; then
  echo "rv64 exception-vector probe reported failure" >&2
  exit 1
fi

echo "rv64 exception vector: nested kernel entry, exact integer restore and nesting balance passed"
