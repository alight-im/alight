#!/bin/sh
# Build the live panic probe image into the directory given: this package,
# kcore, the panic-record half of tarwin-trace and the stack protector's
# runtime of tarwin-security compiled as kernel code is
# (Embedded Swift, no allocation), linked with the entry assembly at the
# start of the sbsa-ref machine's RAM.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
trace=$(CDPATH= cd -- "$root/../tarwin-trace/Sources/TarwinTrace" && pwd)
security=$(CDPATH= cd -- "$root/../tarwin-security" && pwd)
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
# The section 28.4 record writer, its validator and boot-time collection,
# and what a record's tails are read from: the kernel log, the per-CPU trace
# rings and their events. These files of the trace package import no other
# package; the rest of it (object authority, system calls) is not part of a
# panic.
object TarwinTrace -emit-module -emit-module-path "$out/TarwinTrace.swiftmodule" \
  "$trace/Panic.swift" "$trace/PanicCapture.swift" "$trace/Recovery.swift" \
  "$trace/Diagnostics.swift" "$trace/DiagnosticReport.swift" "$trace/KernelLog.swift" \
  "$trace/LogMemory.swift" "$trace/Rings.swift" "$trace/RingMemory.swift" \
  "$trace/KernelEvents.swift" "$trace/PanicTails.swift" "$trace/CrashReport.swift"
object TarwinPanicEntry -I "$out" -emit-module \
  -emit-module-path "$out/TarwinPanicEntry.swiftmodule" "$root"/Sources/TarwinPanicEntry/*.swift
# What joins the two: the record of the capture area, the kernel log and
# the trace rings (the `record` package of this one).
object TarwinPanicRecord -I "$out" -emit-module \
  -emit-module-path "$out/TarwinPanicRecord.swiftmodule" \
  "$root"/record/Sources/TarwinPanicRecord/*.swift
# The kernel's stack guard and `__stack_chk_fail` (tarwin-security), which
# calls the panic entry.
object TarwinSecurity -emit-module -emit-module-path "$out/TarwinSecurity.swiftmodule" \
  "$security"/Sources/TarwinSecurity/*.swift "$security/stack-protector/StackProtectorRuntime.swift"
# One frame compiled the way kernel frames are, with the stack protector on.
# The rest of the probe is not: its boot routine is live while the guard is
# installed, and its interrupt and panic paths must not depend on it.
nice -n 10 swiftc -wmo -parse-as-library -target aarch64-none-none-elf \
  -enable-experimental-feature Embedded -Osize -no-allocations -Xcc -mgeneral-regs-only \
  -Xfrontend -function-sections -module-name ProtectedFrame \
  -emit-module -emit-module-path "$out/ProtectedFrame.swiftmodule" \
  "$here/ProtectedFrame.swift" -c -o "$out/ProtectedFrame.o"
llvm-nm --undefined-only "$out/ProtectedFrame.o" | grep -q ' __stack_chk_fail$' || {
  echo "the protected frame was compiled without a stack guard check" >&2; exit 1; }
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
  "$out/TarwinPanicEntry.o" "$out/TarwinPanicRecord.o" "$out/TarwinPanic.o" "$out/TarwinSecurity.o" \
  "$out/ProtectedFrame.o" "$out/TarwinTrace.o" "$out/KCore.o" \
  -o "$out/live-panic-probe.elf"
