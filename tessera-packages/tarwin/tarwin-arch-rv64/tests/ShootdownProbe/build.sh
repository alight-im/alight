#!/bin/sh
# Build the cross-hart invalidation probe into the directory given: two
# images, which are the package's Swift code and kcore compiled as kernel
# code is (Embedded Swift, integer registers only, landing pads, no
# allocation) linked in the upper half with the entry assembly, and the
# machine-mode firmware they run under, which is the IPI probe's. The first
# image invalidates single leaves with SFENCE.VMA, the second with
# SINVAL.VMA. `run.sh` executes them on QEMU.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../rv64-clang.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
out=$1

"$clang" --target=riscv64-unknown-elf -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -march=rv64imafdc_zicsr_zicfilp1p0 \
  -c "$here/Boot.S" -o "$out/Boot.o"
"$clang" --target=riscv64-unknown-elf -march=rv64imafdc -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -c \
  "$root/Sources/TarwinArchRv64Asm/Entry.S" -o "$out/Entry.o"
"$clang" --target=riscv64-unknown-elf -march=rv64i -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -c \
  "$root/Sources/TarwinArchRv64Asm/Memory.S" -o "$out/Memory.o"

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  nice -n 10 swiftc -wmo -parse-as-library -target riscv64-none-none-eabi \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -march=rv64imac_zicsr_zicfilp1p0 -Xcc -mabi=lp64 \
    -Xcc -menable-experimental-extensions -Xcc -fcf-protection=branch \
    -Xcc -mcf-branch-label-scheme=unlabeled \
    -Xcc -mcmodel=medany -Xllvm -enable-machine-outliner=never \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -module-name "$module" "$@" -c -o "$out/$module.o"
}
object KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" \
  "$kcore"/Sources/KCore/*.swift
object TarwinArchRv64 -I "$out" -emit-module \
  -emit-module-path "$out/TarwinArchRv64.swiftmodule" \
  "$root"/Sources/TarwinArchRv64/*.swift
object ShootdownProbe -I "$out" "$here/Probe.swift"
object ShootdownProbeSvinval -I "$out" -D SVINVAL "$here/Probe.swift"

# Linked in the upper half, loaded at physical addresses (section 6.6): the
# entry point is the physical address of _start. Text, constants and data
# are on separate 4 KiB pages so each gets its own permissions.
cat >"$out/layout.ld" <<'LAYOUT'
OFFSET = 0xffff800000000000;
ENTRY(probe_physical_start)
PHDRS { text PT_LOAD FLAGS(5); rodata PT_LOAD FLAGS(4); data PT_LOAD FLAGS(6); }
SECTIONS {
  . = OFFSET + 0x80200000;
  probe_text_start = .;
  .text : AT(ADDR(.text) - OFFSET) { KEEP(*(.text.boot)) *(.text*) } :text
  . = ALIGN(4096);
  probe_rodata_start = .;
  .rodata : AT(ADDR(.rodata) - OFFSET) { *(.rodata*) *(.srodata*) } :rodata
  . = ALIGN(4096);
  probe_data_start = .;
  .data : AT(ADDR(.data) - OFFSET) { *(.data*) *(.sdata*) *(.got*) } :data
  .bss : AT(ADDR(.bss) - OFFSET) { *(.sbss*) *(.bss*) *(COMMON) } :data
  . = ALIGN(4096);
  probe_image_end = .;
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note.GNU-stack) *(.eh_frame*) *(.riscv.attributes) }
}
probe_physical_start = _start - OFFSET;
LAYOUT

for image in ShootdownProbe ShootdownProbeSvinval; do
  ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/$image.o" \
    "$out/TarwinArchRv64.o" "$out/KCore.o" "$out/Entry.o" "$out/Memory.o" \
    --defsym=tarwin_kernel_bootstrap=probe_fail \
    -o "$out/$image.elf"
done

# The firmware: machine mode, at the start of memory, integer registers only.
"$clang" --target=riscv64-unknown-elf -march=rv64imac_zicsr -mabi=lp64 -mno-relax \
  -c "$here/../IPIProbe/Monitor.S" -o "$out/MonitorEntry.o"
nice -n 10 swiftc -wmo -parse-as-library -target riscv64-none-none-eabi \
  -enable-experimental-feature Embedded -enable-experimental-feature Extern \
  -Osize -no-allocations -Xcc -march=rv64imac_zicsr -Xcc -mabi=lp64 -Xcc -mcmodel=medany \
  -Xfrontend -disable-stack-protector \
  -module-name IPIMonitor "$here/../IPIProbe/Monitor.swift" -c -o "$out/Monitor.o"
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
ld.lld --gc-sections -T "$out/monitor.ld" "$out/MonitorEntry.o" "$out/Monitor.o" \
  "$out/Memory.o" -o "$out/shootdown-monitor.elf"
