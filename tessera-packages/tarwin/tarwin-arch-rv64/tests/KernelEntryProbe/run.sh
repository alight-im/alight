#!/bin/sh
# Execute the real rv64 kernel entry on QEMU. The probe is
# assembly-only because the primitive under test is architecture-private
# assembly; the UART is the harness output path, not kernel functionality.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../rv64-clang.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${RV64_QEMU:-qemu-system-riscv64}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
cpu=rv64,smstateen=on,v=on,zicfilp=on,zicfiss=on,zimop=on,zcmop=on

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "rv64 kernel entry: NOT RUN, no $qemu"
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
  echo "rv64 kernel entry: NOT RUN, $("$qemu" --version | head -n 1) has no Smstateen, Zicfilp and Zicfiss; set RV64_QEMU to one that does (9.2 or later)"
  exit 0
fi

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

ld.lld -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/kernel-entry-probe.elf"

set +e
timeout 10s "$qemu" \
  -machine virt -cpu "$cpu" -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial stdio -monitor none -kernel "$out/kernel-entry-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu kernel-entry probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-KERNEL-ENTRY-HART-STATE-AND-BOOT-STACK' "$out/qemu.log" >/dev/null

echo "rv64 kernel entry: hart id and TBIB handoff, closed user access, masked interrupts and boot-stack transition passed"
