#!/bin/sh
# Build the processor-admission probe image into the directory given.  The
# identity primitive under test is the real TarwinArchAarch64Asm entry object;
# the probe itself is deliberately assembly-only so it runs on hosts whose
# compiler does not ship the freestanding Embedded Swift runtime.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$1

. "$here/../compile-queue.sh"

aarch64_swiftq_compile clang --target=aarch64-none-elf -c "$here/Boot.S" -o "$out/Boot.o"
aarch64_swiftq_compile clang --target=aarch64-none-elf -c \
  "$root/Sources/TarwinArchAarch64Asm/Entry.S" -o "$out/Entry.o"
aarch64_swiftq_compile clang --target=aarch64-none-elf -c \
  "$root/Sources/TarwinArchAarch64Asm/Memory.S" -o "$out/Memory.o"

cat >"$out/layout.ld" <<'LAYOUT'
ENTRY(_start)
SECTIONS {
  . = 0x40200000;
  .text : { KEEP(*(.text.boot)) *(.text*) }
  .rodata : { *(.rodata*) *(.srodata*) }
  .data : { *(.data*) *(.got*) }
  .bss : { *(.bss*) *(COMMON) }
  /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) }
}
LAYOUT

# The probe boots by itself, starts no other CPU, has no threads and takes
# no exception; Boot.S supplies failing definitions for those composition
# entry points.
aarch64_swiftq_compile ld.lld --gc-sections -T "$out/layout.ld" \
  "$out/Boot.o" "$out/Entry.o" "$out/Memory.o" \
  -o "$out/processor-admission-probe.elf"
