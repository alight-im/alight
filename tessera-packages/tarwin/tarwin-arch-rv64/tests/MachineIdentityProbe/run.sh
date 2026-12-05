#!/bin/sh
# Execute the real rv64 SBI machine-identity object on QEMU. The probe is
# assembly-only because the primitive under test is architecture-private
# assembly; the UART is the harness output path, not kernel functionality.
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

ld.lld -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/machine-identity-probe.elf"

set +e
timeout 10s qemu-system-riscv64 \
  -machine virt -cpu rv64 -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial stdio -monitor none -kernel "$out/machine-identity-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu machine-identity probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-MACHINE-IDENTITY-SBI-BASE' "$out/qemu.log" >/dev/null

echo "rv64 machine identity: SBI BASE bare-metal round trip passed"
