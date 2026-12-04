#!/bin/sh
# Build the x64 halt idle probe image into the directory given: the idle
# ports, the packages under them and kcore compiled as kernel code is
# (Embedded Swift, general-purpose registers only, no red zone, landing
# pads, no allocation), linked in the upper half with this package's idle
# assembly and the architecture package's. `run.sh` executes the image on
# QEMU.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ports=$(CDPATH= cd -- "$here/../.." && pwd)
tarwin=$(CDPATH= cd -- "$ports/../.." && pwd)
arch=$tarwin/tarwin-arch-x64
out=$1

assemble() { # source, object name
  clang --target=x86_64-unknown-elf -ffreestanding -c "$1" -o "$out/$2.o"
}
assemble "$here/Boot.S" Boot
assemble "$ports/Sources/TarwinPowerPortsX64Asm/Idle.S" Idle
assemble "$arch/Sources/TarwinArchX64Asm/Entry.S" Entry
assemble "$arch/Sources/TarwinArchX64Asm/Memory.S" Memory

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  nice -n 10 swiftc -wmo -parse-as-library -target x86_64-unknown-none-elf \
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
object HaltIdleProbe "$here/Probe.swift"

# Linked in the upper half, loaded at physical addresses (section 6.6): the
# PVH note names the physical address of _start. Text, constants and data
# are on separate 4 KiB pages so each gets its own permissions.
cat >"$out/layout.ld" <<'LAYOUT'
OFFSET = 0xffff800000000000;
ENTRY(probe_physical_start)
PHDRS { text PT_LOAD FLAGS(5); rodata PT_LOAD FLAGS(4); data PT_LOAD FLAGS(6); note PT_NOTE FLAGS(4); }
SECTIONS {
  . = OFFSET + 0x100000;
  .text : AT(ADDR(.text) - OFFSET) { KEEP(*(.text.boot)) *(.text*) } :text
  . = ALIGN(4096);
  .note.Xen : AT(ADDR(.note.Xen) - OFFSET) { KEEP(*(.note.Xen)) } :rodata :note
  .rodata : AT(ADDR(.rodata) - OFFSET) { *(.rodata*) } :rodata
  . = ALIGN(4096);
  .data : AT(ADDR(.data) - OFFSET) { *(.data*) *(.got*) } :data
  .bss : AT(ADDR(.bss) - OFFSET) { *(.bss*) *(COMMON) } :data
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note.GNU-stack) *(.eh_frame*) }
}
probe_physical_start = _start - OFFSET;
LAYOUT

# The probe takes its interrupts itself and starts no thread and no other
# CPU: the kernel upcalls of the architecture package's entry code, which
# nothing here reaches, lead to the failure exit.
ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/HaltIdleProbe.o" \
  "$out/TarwinPowerPorts.o" "$out/TarwinPower.o" "$out/TarwinSched.o" "$out/TarwinTime.o" \
  "$out/TarwinArchX64.o" "$out/KCore.o" "$out/Idle.o" "$out/Entry.o" "$out/Memory.o" \
  --wrap=tarwin_power_x64_halt --wrap=tarwin_power_x64_port_idle \
  --defsym=tarwin_kernel_bootstrap=probe_fail \
  --defsym=tarwin_kernel_thread_exit=probe_fail \
  --defsym=tarwin_x64_exception_dispatch=probe_fail \
  --defsym=tarwin_x64_thread_work=probe_fail \
  -o "$out/halt-idle-probe.elf"
