#!/bin/sh
# Build the x64 terminal-power-port probe images into the directory given:
# the power port, the packages under it and kcore compiled as kernel code is
# (Embedded Swift, general-purpose registers only, no red zone, landing
# pads, no allocation), linked in the upper half with the architecture
# package's entry assembly. One image ends in ACPI S5 power-off through the
# word access form, one through the byte access form and one in the FADT
# reset-register reset; `run.sh` executes all three on QEMU.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ports=$(CDPATH= cd -- "$here/../.." && pwd)
tarwin=$(CDPATH= cd -- "$ports/../.." && pwd)
arch=$tarwin/tarwin-arch-x64
out=$1

# Embedded Swift's freestanding standard library is in the swift.org
# toolchains, not in Xcode's compiler. TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC,
# EMBEDDED_SWIFTC or SWIFTC names the compiler; its sibling clang and LLD are
# used for assembly and linking unless the corresponding toolchain variable
# says otherwise. Every compiler and linker invocation goes through the
# machine-wide queue.
queue=${TARWIN_SWIFTQ:-}
if [ -z "$queue" ]; then queue=$(command -v swiftq 2>/dev/null || true); fi
if [ -z "$queue" ]; then
  echo "swiftq is required for compiler invocations" >&2
  exit 2
fi
queued() {
  if [ "${TARWIN_SCRIPT_QUEUE:-}" = yes ] || [ -n "${SWIFTQ_HELD:-}" ]; then
    "$@"
  else
    "$queue" run "$@"
  fi
}

compiler=${TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC:-${EMBEDDED_SWIFTC:-${SWIFTC:-swiftc}}}
case $compiler in
  */*) ;;
  *) compiler=$(command -v "$compiler" 2>/dev/null || true) ;;
esac
if [ -z "$compiler" ] || [ ! -x "$compiler" ]; then
  echo "no Embedded Swift compiler; set EMBEDDED_SWIFTC" >&2
  exit 2
fi
compiler_bin=$(CDPATH= cd -- "$(dirname -- "$compiler")" && pwd)
if [ -n "${TARWIN_EMBEDDED_TOOLCHAIN_CLANG:-}" ]; then
  clang=$TARWIN_EMBEDDED_TOOLCHAIN_CLANG
elif [ -n "${EMBEDDED_CLANG:-}" ]; then
  clang=$EMBEDDED_CLANG
elif [ -x "$compiler_bin/clang" ]; then
  clang=$compiler_bin/clang
else
  clang=clang
fi
if [ -n "${TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD:-}" ]; then
  lld=$TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD
elif [ -n "${EMBEDDED_LLD:-}" ]; then
  lld=$EMBEDDED_LLD
elif [ -x "$compiler_bin/ld.lld" ]; then
  lld=$compiler_bin/ld.lld
else
  lld=ld.lld
fi

cat >"$out/embedded-check.swift" <<'SWIFT'
@_cdecl("embedded_check")
func embeddedCheck() -> Int { 1 }
SWIFT
if ! queued "$compiler" -target x86_64-unknown-none-elf -parse-as-library \
  -enable-experimental-feature Embedded -enable-experimental-feature Extern \
  -wmo -Osize -no-allocations -c "$out/embedded-check.swift" \
  -o "$out/embedded-check.o" 2>"$out/embedded-check.log"; then
  cat "$out/embedded-check.log" >&2
  echo "$compiler cannot compile Embedded Swift for x86_64-unknown-none-elf;" >&2
  echo "set EMBEDDED_SWIFTC to a swift.org toolchain compiler" >&2
  exit 2
fi
rm -f "$out/embedded-check.swift" "$out/embedded-check.o" "$out/embedded-check.log"

assemble() { # source, object name
  queued "$clang" --target=x86_64-unknown-elf -ffreestanding -c "$1" -o "$out/$2.o"
}
assemble "$here/Boot.S" Boot
assemble "$arch/Sources/TarwinArchX64Asm/Entry.S" Entry
assemble "$arch/Sources/TarwinArchX64Asm/Memory.S" Memory

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  queued "$compiler" -wmo -parse-as-library -target x86_64-unknown-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone \
    -Xcc -fcf-protection=full \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -I "$out" -module-name "$module" "$@" -c -o "$out/$module.o"
}
library() { # module, source directory
  object "$1" -emit-module -emit-module-path "$out/$1.swiftmodule" "$2"/*.swift
}
library KCore "$tarwin/kcore/Sources/KCore"
library TarwinTime "$tarwin/tarwin-time/Sources/TarwinTime"
library TarwinSched "$tarwin/tarwin-sched/Sources/TarwinSched"
library TarwinPower "$tarwin/tarwin-power/Sources/TarwinPower"
library TarwinArchX64 "$arch/Sources/TarwinArchX64"
library TarwinPowerPorts "$ports/Sources/TarwinPowerPorts"
object X64SystemPowerOffProbe "$here/Probe.swift"
object X64SystemPowerOffByteProbe -D TERMINAL_BYTE "$here/Probe.swift"
object X64SystemPowerRestartProbe -D TERMINAL_RESTART "$here/Probe.swift"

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

# The probe takes no interrupt and starts no thread and no other CPU: the
# kernel upcalls of the architecture package's entry code, which
# nothing here reaches, lead to the failure exit.
link_probe() { # probe object, output ELF
  queued "$lld" --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$1" \
    "$out/TarwinPowerPorts.o" "$out/TarwinPower.o" "$out/TarwinSched.o" "$out/TarwinTime.o" \
    "$out/TarwinArchX64.o" "$out/KCore.o" "$out/Entry.o" "$out/Memory.o" \
    --defsym=tarwin_kernel_bootstrap=probe_fail \
    --defsym=tarwin_kernel_thread_exit=probe_fail \
    --defsym=tarwin_x64_exception_dispatch=probe_fail \
    --defsym=tarwin_x64_thread_work=probe_fail \
    -o "$2"
}
link_probe "$out/X64SystemPowerOffProbe.o" "$out/x64-system-power-off-probe.elf"
link_probe "$out/X64SystemPowerOffByteProbe.o" "$out/x64-system-power-off-byte-probe.elf"
link_probe "$out/X64SystemPowerRestartProbe.o" "$out/x64-system-power-restart-probe.elf"
