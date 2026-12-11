#!/bin/sh
# Execute the aarch64 memory routines (memcpy, memmove, memset, memcmp, bcmp)
# on QEMU, driven by Embedded Swift compiled as kernel code is.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
. "$here/../compile-queue.sh"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

aarch64_swiftq_compile clang --target=aarch64-none-elf -c "$here/Boot.S" -o "$out/Boot.o"
aarch64_swiftq_compile clang --target=aarch64-none-elf -c \
  "$root/Sources/TarwinArchAarch64Asm/Memory.S" -o "$out/Memory.o"
aarch64_swiftq_compile swiftc -wmo -parse-as-library -target aarch64-none-none-elf \
  -enable-experimental-feature Embedded -enable-experimental-feature Extern \
  -O -no-allocations -Xcc -mgeneral-regs-only -Xfrontend -disable-stack-protector \
  -module-name MemoryRoutinesProbe "$here/Probe.swift" -c -o "$out/Probe.o"

# The routines are leaves: they call nothing, so nothing else is needed to
# link an image that uses them.
if aarch64_swiftq_compile llvm-nm --undefined-only "$out/Memory.o" | grep . >&2; then
  echo "the memory routines reference another symbol" >&2
  exit 1
fi

# Each is a branch target (kernel text may be mapped guarded), and none
# touches the stack or a floating-point or vector register.
for symbol in memcpy memmove memset memcmp bcmp; do
  # memcpy and bcmp share an address with memmove and memcmp, and a
  # disassembly labels an address once: find the instruction by address.
  address=$(aarch64_swiftq_compile llvm-nm "$out/Memory.o" | awk -v symbol="$symbol" '$3 == symbol { print $1 }' \
    | sed 's/^0*//')
  first=$(aarch64_swiftq_compile llvm-objdump -d "$out/Memory.o" | awk -v at="${address:-0}:" '$1 == at { print; exit }')
  printf '%s\n' "$first" | grep -Eq '[[:space:]]bti[[:space:]]+c' || {
    echo "$symbol lacks bti c" >&2
    exit 1
  }
done
if aarch64_swiftq_compile llvm-objdump -d --no-show-raw-insn "$out/Memory.o" \
  | awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' | sed 's/<[^>]*>//g' \
  | grep -E '(^|[[:space:],[{(])(sp|x29|x30|[vqdshbz][0-9]+)([] ,.})]|$)' >&2; then
  echo "the memory routines use the stack, the link register or a vector register" >&2
  exit 1
fi

cat >"$out/layout.ld" <<'LAYOUT'
ENTRY(_start)
SECTIONS {
  . = 0x40080000;
  .text : { *(.text.boot) *(.text*) }
  .rodata : { *(.rodata*) }
  .data : { *(.data*) }
  .bss : { *(.bss*) *(COMMON) }
}
LAYOUT
aarch64_swiftq_compile ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/Probe.o" "$out/Memory.o" \
  -o "$out/memory-probe.elf"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/memory-probe.elf" \
  -semihosting-config enable=on,target=native -icount shift=0 \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu memory-routines probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-MEMORY-ROUTINES' "$out/qemu.log" >/dev/null

echo "aarch64 memory routines: copies, overlapping moves, fills and comparisons passed with alignment checking on"
