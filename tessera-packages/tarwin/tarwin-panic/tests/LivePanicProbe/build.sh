#!/bin/sh
# Build the live panic probe image into the directory given: this package,
# kcore and the panic-record half of tarwin-trace compiled as kernel code is
# (Embedded Swift, no allocation), linked with the entry assembly at the
# start of the sbsa-ref machine's RAM.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
trace=$(CDPATH= cd -- "$root/../tarwin-trace/Sources/TarwinTrace" && pwd)
out=$1

clang --target=aarch64-none-elf -c "$here/Boot.S" -o "$out/Boot.o"

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  nice -n 10 swiftc -wmo -parse-as-library -target aarch64-none-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -mgeneral-regs-only \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -module-name "$module" "$@" -c -o "$out/$module.o"
}
object KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" \
  "$kcore"/Sources/KCore/*.swift
object TarwinPanic -I "$out" -emit-module -emit-module-path "$out/TarwinPanic.swiftmodule" \
  "$root"/Sources/TarwinPanic/*.swift
# The section 28.4 record writer, its validator and boot-time collection.
# These files of the trace package import nothing; the rest of it (rings
# shared with user space, system calls) is not part of a panic.
object TarwinTrace -emit-module -emit-module-path "$out/TarwinTrace.swiftmodule" \
  "$trace/Panic.swift" "$trace/PanicCapture.swift" "$trace/Recovery.swift" \
  "$trace/Diagnostics.swift" "$trace/KernelLog.swift" "$trace/Rings.swift" \
  "$trace/CrashReport.swift"
object LivePanicProbe -I "$out" "$here/Probe.swift"

cat >"$out/layout.ld" <<'LAYOUT'
ENTRY(_start)
SECTIONS {
  . = 0x10000000000;
  .text : { KEEP(*(.text.boot)) *(.text*) }
  .rodata : { *(.rodata*) *(.srodata*) }
  . = ALIGN(4096);
  .data : { *(.data*) *(.got*) }
  . = ALIGN(16);
  probe_bss_start = .;
  .bss : { *(.bss*) *(COMMON) }
  . = ALIGN(16);
  probe_bss_end = .;
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note*) *(.eh_frame*) }
}
LAYOUT

ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/LivePanicProbe.o" \
  "$out/TarwinPanic.o" "$out/TarwinTrace.o" "$out/KCore.o" \
  -o "$out/live-panic-probe.elf"
