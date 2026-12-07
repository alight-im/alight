#!/bin/sh
# Execute the real rv64 guest entry and exit on QEMU's hypervisor extension:
# a synchronous and an asynchronous exit, the register exchange, the host
# state that must come back, and the cost of one round trip.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../rv64-clang.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

# QEMU spelled the hypervisor extension x-h before 7.0 and h from then on;
# RV64_QEMU_CPU overrides the choice.
cpu=${RV64_QEMU_CPU:-}
if [ -z "$cpu" ]; then
  major=$(qemu-system-riscv64 --version | sed -n 's/.*version \([0-9][0-9]*\)\..*/\1/p')
  if [ -n "$major" ] && [ "$major" -lt 7 ]; then cpu='rv64,x-h=true'; else cpu='rv64,h=true'; fi
fi

"$clang" --target=riscv64-unknown-elf -march=rv64imafdc -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -c "$here/Boot.S" -o "$out/Boot.o"
"$clang" --target=riscv64-unknown-elf -march=rv64imafdc -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -c \
  "$root/Sources/TarwinArchRv64Asm/Entry.S" -o "$out/Entry.o"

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
ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" \
  -o "$out/guest-probe.elf"

# -icount makes both the instruction count and the timer deterministic.
set +e
timeout 30s qemu-system-riscv64 \
  -machine virt -cpu "$cpu" -accel tcg -icount shift=0 -smp 1 -m 128M \
  -nodefaults -nographic -serial stdio -monitor none \
  -kernel "$out/guest-probe.elf" >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu guest-entry probe exited with status $status" >&2
  exit 1
fi
if grep -Fq 'RV64-HYPERVISOR-CONTROL-NOT-RUN' "$out/qemu.log"; then
  echo "rv64 hypervisor-control execution NOT RUN: required control or state-enable CSR unavailable"
  exit 0
fi
if grep -Fq 'RV64-GUEST-ENTRY-FAILED' "$out/qemu.log"; then
  echo "rv64 guest-entry probe reported failure" >&2
  exit 1
fi
grep -Fx 'RV64-GUEST-ENTRY-EXACT' "$out/qemu.log" >/dev/null

echo "rv64 guest entry: control publication, synchronous and asynchronous exits, register exchange and host state passed"
