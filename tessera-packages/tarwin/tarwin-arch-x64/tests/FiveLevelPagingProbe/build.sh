#!/bin/sh
# Build the five-level paging probe image into the directory given: the
# package's Swift code and kcore compiled as kernel code is (Embedded Swift,
# general-purpose registers only, no red zone, landing pads, no allocation),
# linked in the five-level upper half with the entry assembly. `run.sh`
# executes the image on QEMU and `../check-stack-depth.sh` holds it to the
# section 8.3 stack budget.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../compile-queue.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
out=$1

x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c "$here/Boot.S" -o "$out/Boot.o"
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Memory.S" -o "$out/Memory.o"

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  x64_swiftq_compile swiftc -wmo -parse-as-library -target x86_64-unknown-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone \
    -Xcc -fcf-protection=full \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -module-name "$module" "$@" -c -o "$out/$module.o"
}
object KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" \
  "$kcore"/Sources/KCore/*.swift
object TarwinArchX64 -I "$out" -emit-module \
  -emit-module-path "$out/TarwinArchX64.swiftmodule" \
  "$root"/Sources/TarwinArchX64/*.swift
object FiveLevelPagingProbe -I "$out" "$here/Probe.swift"

# Linked in the upper half, loaded at physical addresses (section 6.6): the
# PVH note names the physical address of _start. Text, constants and data
# are on separate 4 KiB pages so each gets its own permissions.
cat >"$out/layout.ld" <<'LAYOUT'
OFFSET = 0xff00000000000000;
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

x64_swiftq_compile ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/FiveLevelPagingProbe.o" \
  "$out/TarwinArchX64.o" "$out/KCore.o" "$out/Entry.o" "$out/Memory.o" \
  --defsym=tarwin_kernel_bootstrap=probe_fail \
  --defsym=tarwin_kernel_thread_exit=probe_fail \
  --defsym=tarwin_x64_exception_dispatch=probe_fail \
  --defsym=tarwin_x64_thread_work=probe_fail \
  -o "$out/five-level-paging-probe.elf"
