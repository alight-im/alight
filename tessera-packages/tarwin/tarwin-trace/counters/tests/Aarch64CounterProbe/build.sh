#!/bin/sh
# Build the counter probe image into the directory given: the package's
# Swift code compiled as kernel code is (Embedded Swift, general-purpose
# registers only, no allocation), linked with its register accessors and
# the entry assembly at the address QEMU's virt machine loads a kernel.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$1

clang --target=aarch64-none-elf -c "$here/Boot.S" -o "$out/Boot.o"
clang --target=aarch64-none-elf -c \
  "$root/Sources/TarwinCountersAsm/Arm.S" -o "$out/Arm.o"

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  nice -n 10 swiftc -wmo -parse-as-library -target aarch64-none-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -mgeneral-regs-only -Xcc -mbranch-protection=standard \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -module-name "$module" "$@" -c -o "$out/$module.o"
}
object TarwinCounters -emit-module \
  -emit-module-path "$out/TarwinCounters.swiftmodule" \
  "$root"/Sources/TarwinCounters/*.swift
object CounterProbe -I "$out" "$here/Probe.swift"

cat >"$out/layout.ld" <<'LAYOUT'
ENTRY(_start)
SECTIONS {
  . = 0x40080000;
  .text : { KEEP(*(.text.boot)) *(.text*) }
  .rodata : { *(.rodata*) *(.srodata*) }
  .data : { *(.data*) *(.got*) }
  .bss : { *(.bss*) *(COMMON) }
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note*) *(.eh_frame*) }
}
LAYOUT

ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/CounterProbe.o" \
  "$out/TarwinCounters.o" "$out/Arm.o" -o "$out/counter-probe.elf"
