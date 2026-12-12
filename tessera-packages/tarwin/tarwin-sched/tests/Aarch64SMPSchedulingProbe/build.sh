#!/bin/sh
# Build the multiprocessor scheduling probe image into the directory given:
# kcore, the aarch64 architecture package, TarwinTime and its deep lane,
# TarwinSched, TarwinSchedEnergy and TarwinSchedKernel compiled as
# kernel code is (Embedded Swift, general-purpose registers only, no allocation),
# linked with the architecture's entry assembly (which carries the PSCI call
# the other processors are started with) and TarwinTime's counter and timer
# veneers at the address QEMU's virt machine loads a kernel.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
. "$root/swiftq.sh"
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
arch=$(CDPATH= cd -- "$root/../tarwin-arch-aarch64" && pwd)
time=$(CDPATH= cd -- "$root/../tarwin-time" && pwd)
out=$1

tarwin_sched_compile clang --target=aarch64-none-elf -c "$here/Boot.S" -o "$out/Boot.o"
tarwin_sched_compile clang --target=aarch64-none-elf -c \
  "$arch/Sources/TarwinArchAarch64Asm/Entry.S" -o "$out/Entry.o"
tarwin_sched_compile clang --target=aarch64-none-elf -c \
  "$arch/Sources/TarwinArchAarch64Asm/Memory.S" -o "$out/Memory.o"
for veneer in ArmCounter ArmTimer; do
  tarwin_sched_compile swift "$time/tools/$veneer.swift" >"$out/$veneer.S"
  tarwin_sched_compile clang --target=aarch64-none-elf -c "$out/$veneer.S" -o "$out/$veneer.o"
done

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  tarwin_sched_compile swiftc -wmo -parse-as-library -target aarch64-none-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -mgeneral-regs-only -Xcc -mbranch-protection=standard \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -module-name "$module" -I "$out" "$@" -c -o "$out/$module.o"
}
object KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" \
  "$kcore"/Sources/KCore/*.swift
object TarwinArchAarch64 -emit-module \
  -emit-module-path "$out/TarwinArchAarch64.swiftmodule" \
  "$arch"/Sources/TarwinArchAarch64/*.swift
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

# The probe boots by itself and its threads never return.
tarwin_sched_compile ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/SMPSchedulingProbe.o" \
  "$out/TarwinSchedKernel.o" "$out/TarwinSchedEnergy.o" "$out/TarwinSched.o" \
  "$out/TarwinTimeDeep.o" "$out/TarwinTime.o" \
  "$out/TarwinArchAarch64.o" "$out/KCore.o" \
  "$out/Entry.o" "$out/Memory.o" "$out/ArmCounter.o" "$out/ArmTimer.o" \
  --defsym=tarwin_kernel_bootstrap=probe_fail \
  --defsym=tarwin_kernel_secondary_bootstrap=probe_fail \
  --defsym=tarwin_kernel_thread_exit=probe_fail \
  -o "$out/smp-scheduling-probe.elf"
