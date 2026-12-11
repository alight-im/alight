#!/bin/sh
# Execute the x64 memory routines (memcpy, memmove, memset, memcmp, bcmp)
# and sixteen-byte atomic publication primitive on QEMU, driven by Embedded
# Swift compiled as kernel code is.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../compile-queue.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c "$here/Boot.S" -o "$out/Boot.o"
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Memory.S" -o "$out/Memory.o"
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Atomic16.S" -o "$out/Atomic16.o"
x64_swiftq_compile swiftc -wmo -parse-as-library -target x86_64-unknown-none-elf \
  -enable-experimental-feature Embedded -enable-experimental-feature Extern \
  -O -no-allocations -Xcc -mno-red-zone \
  -Xfrontend -disable-stack-protector \
  -module-name MemoryRoutinesProbe "$here/Probe.swift" -c -o "$out/Probe.o"

# The routines are leaves: they call nothing, so nothing else is needed to
# link an image that uses them.
if llvm-nm --undefined-only "$out/Memory.o" | grep . >&2; then
  echo "the memory routines reference another symbol" >&2
  exit 1
fi

# Each is an indirect-branch target (kernel text runs with IBT on).
for symbol in memcpy memmove memset memcmp bcmp; do
  # memcpy and bcmp share an address with memmove and memcmp, and a
  # disassembly labels an address once: find the instruction by address.
  address=$(llvm-nm "$out/Memory.o" | awk -v symbol="$symbol" '$3 == symbol { print $1 }' \
    | sed 's/^0*//')
  first=$(llvm-objdump -d "$out/Memory.o" | awk -v at="${address:-0}:" '$1 == at { print; exit }')
  printf '%s\n' "$first" | grep -Eq '[[:space:]]endbr64' || {
    echo "$symbol lacks endbr64" >&2
    exit 1
  }
done
# None touches the stack, a callee-saved register, the direction flag or a
# floating-point or vector register; the only stack use is the final ret.
if llvm-objdump -d --no-show-raw-insn "$out/Memory.o" \
  | awk -F'\t' 'NF >= 2 { print $2 " " $3 }' \
  | grep -E '%[re]?(sp|bp|bx)|%[sb]pl|%[bs]p|%b[lhx]|%r1[1-5]|%[xyz]mm|%mm[0-7]|%st|^[[:space:]]*(push|pop|call|std|enter|leave)' >&2; then
  echo "the memory routines use the stack, a callee-saved register, DF or a vector register" >&2
  exit 1
fi

# The atomic publication is exactly the architectural locked CMPXCHG16B
# sequence. It is a leaf, uses no vector state or direction flag, preserves
# RBX across its externally visible boundary and starts with a landing pad.
llvm-objdump -d --no-show-raw-insn "$out/Atomic16.o" >"$out/atomic16.disassembly"
grep -F 'cmpxchg16b' "$out/atomic16.disassembly" >/dev/null
grep -F 'lock' "$out/atomic16.disassembly" >/dev/null
if [ "$(grep -c 'cmpxchg16b' "$out/atomic16.disassembly")" -ne 1 ]; then
  echo "the atomic16 primitive does not perform exactly one cmpxchg16b" >&2
  exit 1
fi
if ! tr -s '[:space:]' ' ' <"$out/atomic16.disassembly" | grep -F 'movq %rbx, %r8' >/dev/null ||
  ! tr -s '[:space:]' ' ' <"$out/atomic16.disassembly" | grep -F 'movq %r8, %rbx' >/dev/null; then
  echo "the atomic16 primitive does not preserve RBX" >&2
  exit 1
fi
if awk -F'\t' 'NF >= 2 { print $2 " " $3 }' "$out/atomic16.disassembly" \
  | grep -E '%[xyz]mm|%mm[0-7]|%st|^[[:space:]]*(push|pop|call|std|enter|leave)' >&2; then
  echo "the atomic16 primitive uses the stack, a call, DF or a vector register" >&2
  exit 1
fi
address=$(llvm-nm "$out/Atomic16.o" | awk '$3 == "tarwin_x64_atomic_store16" { print $1 }' \
  | sed 's/^0*//')
first=$(llvm-objdump -d "$out/Atomic16.o" | awk -v at="${address:-0}:" '$1 == at { print; exit }')
printf '%s\n' "$first" | grep -Eq '[[:space:]]endbr64' || {
  echo "tarwin_x64_atomic_store16 lacks endbr64" >&2
  exit 1
}

x64_swiftq_compile ld.lld --gc-sections -T "$here/probe.ld" "$out/Boot.o" "$out/Probe.o" "$out/Memory.o" "$out/Atomic16.o" \
  -o "$out/memory-probe.elf"

# TCG with instruction counting: the cost bounds are in instructions.
set +e
timeout 300s qemu-system-x86_64 \
  -accel tcg -cpu max -smp 1 -m 128 -display none -nodefaults \
  -monitor none -no-reboot -machine q35 -icount shift=0 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/memory-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :
if [ "$status" -ne 33 ]; then
  echo "qemu memory-routines probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-MEMORY-ROUTINES' "$out/uart" >/dev/null

echo "x64 memory routines: copies, overlapping moves, fills, comparisons and atomic16 publication passed with the direction flag left clear"
