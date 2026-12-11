#!/bin/sh
# Build the hard-lockup probe image into the directory given: the package's
# Swift code and kcore compiled as kernel code is (Embedded Swift,
# general-purpose registers only, no red zone, landing pads, no allocation),
# linked in the upper half with the entry assembly. `run.sh` executes the
# image on QEMU. EMBEDDED_SWIFTC (or SWIFTC) names the swift.org compiler
# whose freestanding Embedded library Xcode does not carry; the compiler's
# sibling clang, ld.lld and llvm-objdump are preferred for the rest of the
# image pipeline.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../compile-queue.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
out=$1

compiler=${EMBEDDED_SWIFTC:-${SWIFTC:-swiftc}}
case $compiler in
  */*) ;;
  *) compiler=$(command -v "$compiler" 2>/dev/null || true) ;;
esac
if [ -z "$compiler" ] || [ ! -x "$compiler" ]; then
  echo "no Embedded Swift compiler; set EMBEDDED_SWIFTC" >&2
  exit 2
fi
compiler_bin=$(CDPATH= cd -- "$(dirname -- "$compiler")" && pwd)
if [ -n "${EMBEDDED_CLANG:-}" ]; then
  clang=$EMBEDDED_CLANG
elif [ -x "$compiler_bin/clang" ]; then
  clang=$compiler_bin/clang
else
  clang=clang
fi
if [ -n "${EMBEDDED_LLD:-}" ]; then
  lld=$EMBEDDED_LLD
elif [ -x "$compiler_bin/ld.lld" ]; then
  lld=$compiler_bin/ld.lld
else
  lld=ld.lld
fi
if [ -n "${LLVM_OBJDUMP:-}" ]; then
  objdump=$LLVM_OBJDUMP
elif [ -x "$compiler_bin/llvm-objdump" ]; then
  objdump=$compiler_bin/llvm-objdump
elif command -v llvm-objdump >/dev/null 2>&1; then
  objdump=llvm-objdump
elif command -v xcrun >/dev/null 2>&1 && xcrun -f llvm-objdump >/dev/null 2>&1; then
  objdump=$(xcrun -f llvm-objdump)
else
  echo "no llvm-objdump; set LLVM_OBJDUMP" >&2
  exit 2
fi

cat >"$out/embedded-check.swift" <<'SWIFT'
@_cdecl("embedded_check")
func embeddedCheck() -> Int { 1 }
SWIFT
if ! x64_swiftq_compile "$compiler" -target x86_64-unknown-none-elf -parse-as-library \
  -enable-experimental-feature Embedded -enable-experimental-feature Extern \
  -wmo -Osize -no-allocations -c "$out/embedded-check.swift" \
  -o "$out/embedded-check.o" 2>"$out/embedded-check.log"; then
  cat "$out/embedded-check.log" >&2
  echo "$compiler cannot compile Embedded Swift for x86_64-unknown-none-elf;" >&2
  echo "set EMBEDDED_SWIFTC to a swift.org toolchain compiler" >&2
  exit 2
fi
rm -f "$out/embedded-check.swift" "$out/embedded-check.o" "$out/embedded-check.log"

x64_swiftq_compile "$clang" --target=x86_64-unknown-elf -ffreestanding -c "$here/Boot.S" -o "$out/Boot.o"
x64_swiftq_compile "$clang" --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
x64_swiftq_compile "$clang" --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Memory.S" -o "$out/Memory.o"

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  # First compile the general-purpose-register target exactly. Some toolchains
  # still emit Embedded runtime support for the baseline SSE ABI, so a backend
  # failure there is retried with SSE merely enabled for dead support code;
  # the linked executable is scanned below and may not retain vector or x87
  # register use. Boot.S enables SSE for compiler-emitted copies in probe
  # code, as the other x64 probes do.
  if ! x64_swiftq_compile "$compiler" -wmo -parse-as-library -target x86_64-unknown-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone \
    -Xcc -fcf-protection=full \
    -Xllvm -min-jump-table-entries=2147483647 -Xllvm -trap-unreachable \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -module-name "$module" "$@" -c -o "$out/$module.o" \
    >"$out/$module.exact.log" 2>&1; then
    x64_swiftq_compile "$compiler" -wmo -parse-as-library -target x86_64-unknown-none-elf \
      -enable-experimental-feature Embedded -enable-experimental-feature Extern \
      -enable-experimental-feature RawLayout -enable-builtin-module \
      -Osize -no-allocations -Xcc -mno-red-zone \
      -Xcc -fcf-protection=full \
      -Xllvm -min-jump-table-entries=2147483647 -Xllvm -trap-unreachable \
      -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
      -module-name "$module" "$@" -c -o "$out/$module.o" \
      >"$out/$module.sse.log" 2>&1 || {
        cat "$out/$module.exact.log" >&2
        cat "$out/$module.sse.log" >&2
        return 1
      }
  fi
}
object KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" \
  "$kcore"/Sources/KCore/*.swift
object TarwinArchX64 -I "$out" -emit-module \
  -emit-module-path "$out/TarwinArchX64.swiftmodule" \
  "$root"/Sources/TarwinArchX64/*.swift
object HardLockupProbe -I "$out" "$here/Probe.swift"

# Linked in the upper half, loaded at physical addresses (section 6.6): the
# PVH note names the physical address of _start. Text, constants and data
# are on separate 4 KiB pages so each gets its own permissions.
cat >"$out/layout.ld" <<'LAYOUT'
OFFSET = 0xffff800000000000;
ENTRY(probe_physical_start)
PHDRS { text PT_LOAD FLAGS(5); rodata PT_LOAD FLAGS(4); data PT_LOAD FLAGS(6); note PT_NOTE FLAGS(4); }
SECTIONS {
  . = OFFSET + 0x100000;
  probe_text_start = .;
  .text : AT(ADDR(.text) - OFFSET) { KEEP(*(.text.boot)) *(.text*) } :text
  . = ALIGN(4096);
  probe_rodata_start = .;
  .note.Xen : AT(ADDR(.note.Xen) - OFFSET) { KEEP(*(.note.Xen)) } :rodata :note
  .rodata : AT(ADDR(.rodata) - OFFSET) { *(.rodata*) } :rodata
  . = ALIGN(4096);
  probe_data_start = .;
  .data : AT(ADDR(.data) - OFFSET) { *(.data*) *(.got*) } :data
  .bss : AT(ADDR(.bss) - OFFSET) { *(.bss*) *(COMMON) } :data
  . = ALIGN(4096);
  probe_image_end = .;
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note.GNU-stack) *(.eh_frame*) }
}
probe_physical_start = _start - OFFSET;
LAYOUT

x64_swiftq_compile "$lld" --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/HardLockupProbe.o" \
  "$out/TarwinArchX64.o" "$out/KCore.o" "$out/Entry.o" "$out/Memory.o" \
  --defsym=tarwin_kernel_bootstrap=probe_fail \
  --defsym=tarwin_kernel_thread_exit=probe_fail \
  -o "$out/hard-lockup-probe.elf"

# Garbage collection has already dropped unreferenced runtime support, so
# scanning the exact executable makes the SSE compile fallback incapable of
# weakening the kernel-register evidence: any retained vector or x87 register
# use anywhere in the booted image fails the build before QEMU runs it.
x64_swiftq_compile "$objdump" -d --no-show-raw-insn "$out/hard-lockup-probe.elf" \
  >"$out/hard-lockup-probe.disassembly"
if awk -F'\t' 'NF >= 2 { print $2 " " $3 }' "$out/hard-lockup-probe.disassembly" \
  | grep -E '%[xyz]mm|%mm[0-7]|%st' >&2; then
  echo "the x64 hard-lockup probe image uses a vector or x87 register" >&2
  exit 1
fi
