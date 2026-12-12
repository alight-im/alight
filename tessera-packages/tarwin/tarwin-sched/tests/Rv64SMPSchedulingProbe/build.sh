#!/bin/sh
# Build the multiprocessor scheduling probe into the directory given: the
# image, which is kcore, the rv64 architecture package, TarwinTime and its
# deep lane, TarwinSched, TarwinSchedEnergy and TarwinSchedKernel
# compiled as kernel code is (Embedded Swift, integer registers only,
# landing pads, no allocation)
# linked in the upper half with the
# architecture's entry assembly and TarwinTime's counter and timer veneer,
# and the machine-mode firmware it runs under: this directory's entry and
# calls for four harts, with the architecture package's emulation of the
# instructions the emulator lacks.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
. "$root/swiftq.sh"
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
arch=$(CDPATH= cd -- "$root/../tarwin-arch-rv64" && pwd)
time=$(CDPATH= cd -- "$root/../tarwin-time" && pwd)
monitor=$arch/tests/PreemptionProbe
out=$1

tarwin_sched_compile clang --target=riscv64-unknown-elf -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -march=rv64imafdc_zicsr_zicfilp1p0 \
  -c "$here/Boot.S" -o "$out/Boot.o"
tarwin_sched_compile clang --target=riscv64-unknown-elf -march=rv64imafdc -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -c \
  "$arch/Sources/TarwinArchRv64Asm/Entry.S" -o "$out/Entry.o"
tarwin_sched_compile clang --target=riscv64-unknown-elf -march=rv64i -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -c \
  "$arch/Sources/TarwinArchRv64Asm/Memory.S" -o "$out/Memory.o"
tarwin_sched_compile swift "$time/tools/RvTimer.swift" >"$out/RvTimer.S"
tarwin_sched_compile clang --target=riscv64-unknown-elf -march=rv64i_zicsr -mabi=lp64 -mno-relax \
  -c "$out/RvTimer.S" -o "$out/RvTimer.o"

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  tarwin_sched_compile swiftc -wmo -parse-as-library -target riscv64-none-none-eabi \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -march=rv64imac_zicsr_zicfilp1p0 -Xcc -mabi=lp64 \
    -Xcc -menable-experimental-extensions -Xcc -fcf-protection=branch \
    -Xcc -mcmodel=medany -Xllvm -enable-machine-outliner=never \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -module-name "$module" -I "$out" "$@" -c -o "$out/$module.o"
}
object KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" \
  "$kcore"/Sources/KCore/*.swift
object TarwinArchRv64 -emit-module \
  -emit-module-path "$out/TarwinArchRv64.swiftmodule" \
  "$arch"/Sources/TarwinArchRv64/*.swift
object TarwinTime -emit-module -emit-module-path "$out/TarwinTime.swiftmodule" \
  "$time"/Sources/TarwinTime/*.swift
object TarwinTimeDeep -emit-module -emit-module-path "$out/TarwinTimeDeep.swiftmodule" \
  "$time"/deep/Sources/TarwinTimeDeep/*.swift
object TarwinSched -emit-module -emit-module-path "$out/TarwinSched.swiftmodule" \
  "$root"/Sources/TarwinSched/*.swift
object TarwinSchedEnergy -strict-memory-safety -emit-module \
  -emit-module-path "$out/TarwinSchedEnergy.swiftmodule" \
  "$root"/energy/Sources/TarwinSchedEnergy/*.swift
object TarwinSchedKernel -emit-module \
  -emit-module-path "$out/TarwinSchedKernel.swiftmodule" \
  "$root"/sched-kernel/Sources/TarwinSchedKernel/*.swift
object SMPSchedulingProbe "$here/../SMPSchedulingProbe/Scenario.swift" "$here/Platform.swift"

# Linked in the upper half, loaded at physical addresses (section 6.6): the
# entry point is the physical address of _start.
cat >"$out/layout.ld" <<'LAYOUT'
OFFSET = 0xffff800000000000;
ENTRY(probe_physical_start)
PHDRS { text PT_LOAD FLAGS(5); rodata PT_LOAD FLAGS(4); data PT_LOAD FLAGS(6); }
SECTIONS {
  . = OFFSET + 0x80200000;
  .text : AT(ADDR(.text) - OFFSET) { KEEP(*(.text.boot)) *(.text*) } :text
  . = ALIGN(4096);
  .rodata : AT(ADDR(.rodata) - OFFSET) { *(.rodata*) *(.srodata*) } :rodata
  . = ALIGN(4096);
  .data : AT(ADDR(.data) - OFFSET) { *(.data*) *(.sdata*) *(.got*) } :data
  .bss : AT(ADDR(.bss) - OFFSET) { *(.sbss*) *(.bss*) *(COMMON) } :data
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note.GNU-stack) *(.eh_frame*) *(.riscv.attributes) }
}
probe_physical_start = _start - OFFSET;
LAYOUT

# The probe boots by itself and its threads never return.
tarwin_sched_compile ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/SMPSchedulingProbe.o" \
  "$out/TarwinSchedKernel.o" "$out/TarwinSchedEnergy.o" "$out/TarwinSched.o" \
  "$out/TarwinTimeDeep.o" "$out/TarwinTime.o" \
  "$out/TarwinArchRv64.o" "$out/KCore.o" \
  "$out/Entry.o" "$out/Memory.o" "$out/RvTimer.o" \
  --defsym=tarwin_kernel_bootstrap=probe_fail \
  -o "$out/smp-scheduling-probe.elf"

# The firmware: machine mode, at the start of memory, integer registers only.
tarwin_sched_compile clang --target=riscv64-unknown-elf -march=rv64imac_zicsr -mabi=lp64 -mno-relax \
  -c "$here/Monitor.S" -o "$out/MonitorEntry.o"
tarwin_sched_compile swiftc -wmo -parse-as-library -target riscv64-none-none-eabi \
  -enable-experimental-feature Embedded -enable-experimental-feature Extern \
  -Osize -no-allocations -Xcc -march=rv64imac_zicsr -Xcc -mabi=lp64 -Xcc -mcmodel=medany \
  -Xfrontend -disable-stack-protector \
  -module-name SchedulingMonitor "$monitor/Monitor.swift" "$here/Calls.swift" -c -o "$out/Monitor.o"
cat >"$out/monitor.ld" <<'LAYOUT'
ENTRY(_start)
SECTIONS {
  . = 0x80000000;
  .text : { KEEP(*(.text.boot)) *(.text*) }
  .rodata : { *(.rodata*) *(.srodata*) }
  .data : { *(.data*) *(.sdata*) *(.got*) }
  .bss : { *(.sbss*) *(.bss*) *(COMMON) }
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note.GNU-stack) *(.eh_frame*) *(.riscv.attributes) }
}
LAYOUT
tarwin_sched_compile ld.lld --gc-sections -T "$out/monitor.ld" "$out/MonitorEntry.o" "$out/Monitor.o" \
  "$out/Memory.o" -o "$out/smp-scheduling-monitor.elf"
