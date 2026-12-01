#!/bin/sh
# Execute the real rv64 machine-context object on QEMU: context_init, the
# thread entry and a two-context ping-pong over every piece of switched
# state. See Boot.S for how the vector and shadow-stack instructions run.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../rv64-clang.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

"$clang" --target=riscv64-unknown-elf -march=rv64imafdc -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -c "$here/Boot.S" -o "$out/Boot.o"
"$clang" --target=riscv64-unknown-elf -march=rv64imafdc -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -c \
  "$root/Sources/TarwinArchRv64Asm/Entry.S" -o "$out/Entry.o"
"$clang" --target=riscv64-unknown-elf -march=rv64i -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -c \
  "$root/Sources/TarwinArchRv64Asm/Memory.S" -o "$out/Memory.o"
nice -n 10 swiftc -wmo -parse-as-library -target riscv64-none-none-eabi \
  -enable-experimental-feature Embedded -enable-experimental-feature Extern \
  -O -no-allocations -Xcc -mcmodel=medany -Xfrontend -disable-stack-protector \
  -module-name ContextSwitchEmulator "$here/Emulator.swift" -c -o "$out/Emulator.o"

# The handler runs between the instructions under test: it must leave the
# floating-point registers alone.
if llvm-objdump -d --no-show-raw-insn "$out/Emulator.o" \
  | awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' \
  | grep -E '(^f[a-z.]+\t)|(^|[[:space:],(])f[tsa]?[0-9]+([),]|$)' >&2; then
  echo "the emulator uses a floating-point register" >&2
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
ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" "$out/Emulator.o" \
  "$out/Memory.o" -o "$out/context-probe.elf"

set +e
timeout 20s qemu-system-riscv64 \
  -machine virt -cpu rv64 -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial stdio -monitor none -kernel "$out/context-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu context-switch probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-CONTEXT-SWITCH-EXACT' "$out/qemu.log" >/dev/null
if grep -Fq 'RV64-CONTEXT-SWITCH-FAILED' "$out/qemu.log"; then
  echo "rv64 context-switch probe reported failure" >&2
  exit 1
fi

echo "rv64 machine context: new-thread entry and exact two-context ping-pong passed"
