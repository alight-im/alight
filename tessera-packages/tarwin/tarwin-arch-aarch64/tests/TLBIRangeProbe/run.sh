#!/bin/sh
# Execute the optional stage-one and stage-two range-TLBI selectors on QEMU's
# architected aarch64 CPU. The probe is assembly-only because the mechanism
# under test is the production architecture-private instruction boundary.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
. "$here/../compile-queue.sh"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

aarch64_swiftq_compile clang --target=aarch64-none-elf -c "$here/Boot.S" -o "$out/Boot.o"
aarch64_swiftq_compile clang --target=aarch64-none-elf -c \
  "$root/Sources/TarwinArchAarch64Asm/Entry.S" -o "$out/Entry.o"

cat >"$out/layout.ld" <<'LD'
ENTRY(_start)
SECTIONS {
  . = 0x40080000;
  .text : { *(.text.boot) *(.text*) }
  .rodata : { *(.rodata*) }
  .data : { *(.data*) }
  .bss : { *(.bss*) *(COMMON) }
}
LD

aarch64_swiftq_compile ld.lld -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/tlbi-range-probe.elf"

set +e
timeout 30s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/tlbi-range-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu TLBI range probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-TLBI-RANGE-DISPATCH' "$out/qemu.log" >/dev/null

echo "aarch64 TLBI range: feature gate, stage-one/stage-two selectors, barriers and unknown-selector failure passed"
