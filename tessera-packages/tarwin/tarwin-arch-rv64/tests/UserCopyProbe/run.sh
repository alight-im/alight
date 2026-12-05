#!/bin/sh
# Execute the real rv64 user-copy objects on QEMU. This positive-shape probe
# uses supervisor bare mappings; exact fault redirection is exception-dispatcher
# integration, not claimed here.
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

cat >"$out/layout.ld" <<'EOF'
ENTRY(_start)
SECTIONS {
  . = 0x80200000;
  .text : { *(.text.boot) *(.text*) }
  .rodata : { *(.rodata*) }
  .data : { *(.data*) }
  .bss : { *(.bss*) *(COMMON) }
}
EOF

ld.lld -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/user-copy-probe.elf"

set +e
timeout 10s qemu-system-riscv64 \
  -machine virt -cpu rv64 -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial stdio -monitor none -kernel "$out/user-copy-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu user-copy probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-USER-COPY-SHAPES' "$out/qemu.log" >/dev/null
if grep -Fq 'RV64-USER-COPY-FAILED' "$out/qemu.log"; then
  echo "rv64 user-copy probe reported failure" >&2
  exit 1
fi

echo "rv64 user copies: byte order, alignment shapes, SUM brackets and fail-closed arithmetic passed"
