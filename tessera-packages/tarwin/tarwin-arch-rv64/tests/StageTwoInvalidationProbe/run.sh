#!/bin/sh
# Execute rv64 G-stage replacement and invalidation on QEMU's hypervisor
# extension: a cached nonidentity guest-physical translation must observe the
# new backing after the production HFENCE.GVMA primitive, first for one VMID
# and then through the all-VMID x0 register form.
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
  -o "$out/stage-two-invalidation-probe.elf"

set +e
timeout 20s qemu-system-riscv64 \
  -machine virt -cpu "$cpu" -accel tcg -smp 1 -m 128M \
  -nodefaults -nographic -serial stdio -monitor none \
  -kernel "$out/stage-two-invalidation-probe.elf" >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu stage-two-invalidation probe exited with status $status" >&2
  exit 1
fi
if grep -Fq 'RV64-STAGE-TWO-INVALIDATION-FAILED' "$out/qemu.log"; then
  echo "rv64 stage-two-invalidation probe reported failure" >&2
  exit 1
fi
grep -Fx 'RV64-STAGE-TWO-INVALIDATION-EXACT' "$out/qemu.log" >/dev/null

echo "rv64 stage-two invalidation: shifted guest-physical, per-VMID and all-VMID forms passed"
