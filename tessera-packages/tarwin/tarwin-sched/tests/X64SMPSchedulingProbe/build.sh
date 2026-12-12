#!/bin/sh
# Build the multiprocessor scheduling probe image into the directory given:
# kcore, the x64 architecture package, TarwinTime and its deep lane,
# TarwinSched, TarwinSchedPorts, TarwinSchedEnergy and TarwinSchedKernel
# compiled as kernel code is (Embedded Swift, general-purpose registers
# only, no red zone, landing pads, no allocation),
# linked in the upper half with the architecture's entry assembly and
# TarwinTime's counter and timer veneer.
# `run.sh` executes the image on QEMU.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
. "$root/swiftq.sh"
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
arch=$(CDPATH= cd -- "$root/../tarwin-arch-x64" && pwd)
time=$(CDPATH= cd -- "$root/../tarwin-time" && pwd)
out=$1

tarwin_sched_compile clang --target=x86_64-unknown-elf -ffreestanding -c "$here/Boot.S" -o "$out/Boot.o"
tarwin_sched_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$arch/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
tarwin_sched_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$arch/Sources/TarwinArchX64Asm/Memory.S" -o "$out/Memory.o"
tarwin_sched_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/ports/Sources/TarwinSchedPortsAsm/Status.S" -o "$out/SchedPortsStatus.o"
tarwin_sched_compile swift "$time/tools/X64Timer.swift" kernel >"$out/X64Timer.ll"
tarwin_sched_compile clang --target=x86_64-unknown-elf -Wno-override-module -Oz -mno-red-zone \
  -fcf-protection=full -c "$out/X64Timer.ll" -o "$out/X64Timer.o"

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  tarwin_sched_compile swiftc -wmo -parse-as-library -target x86_64-unknown-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone \
    -Xcc -fcf-protection=full \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -module-name "$module" -I "$out" "$@" -c -o "$out/$module.o"
}
object KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" \
  "$kcore"/Sources/KCore/*.swift
object TarwinArchX64 -emit-module \
  -emit-module-path "$out/TarwinArchX64.swiftmodule" \
  "$arch"/Sources/TarwinArchX64/*.swift
object TarwinTime -emit-module -emit-module-path "$out/TarwinTime.swiftmodule" \
  "$time"/Sources/TarwinTime/*.swift
object TarwinTimeDeep -emit-module -emit-module-path "$out/TarwinTimeDeep.swiftmodule" \
  "$time"/deep/Sources/TarwinTimeDeep/*.swift
object TarwinSched -emit-module -emit-module-path "$out/TarwinSched.swiftmodule" \
  "$root"/Sources/TarwinSched/*.swift
object TarwinSchedPorts -strict-memory-safety -emit-module \
  -emit-module-path "$out/TarwinSchedPorts.swiftmodule" \
  "$root"/ports/Sources/TarwinSchedPorts/*.swift
object TarwinSchedEnergy -strict-memory-safety -emit-module \
  -emit-module-path "$out/TarwinSchedEnergy.swiftmodule" \
  "$root"/energy/Sources/TarwinSchedEnergy/*.swift
object TarwinSchedKernel -emit-module \
  -emit-module-path "$out/TarwinSchedKernel.swiftmodule" \
  "$root"/sched-kernel/Sources/TarwinSchedKernel/*.swift
object SMPSchedulingProbe "$here/../SMPSchedulingProbe/Scenario.swift" "$here/Platform.swift" \
  "$time/tests/X64CounterRate.swift"

# Linked in the upper half, loaded at physical addresses (section 6.6): the
# PVH note names the physical address of _start.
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

# The probe boots by itself and its threads never return.
tarwin_sched_compile ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/SMPSchedulingProbe.o" \
  "$out/TarwinSchedKernel.o" "$out/TarwinSchedPorts.o" "$out/TarwinSchedEnergy.o" \
  "$out/TarwinSched.o" \
  "$out/TarwinTimeDeep.o" "$out/TarwinTime.o" \
  "$out/TarwinArchX64.o" "$out/KCore.o" \
  "$out/Entry.o" "$out/Memory.o" "$out/X64Timer.o" "$out/SchedPortsStatus.o" \
  --defsym=tarwin_kernel_bootstrap=probe_fail \
  --defsym=tarwin_kernel_thread_exit=probe_fail \
  -o "$out/smp-scheduling-probe.elf"
