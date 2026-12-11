#!/bin/sh
# Build the firmware-idle probe image into the directory given: the
# package's Swift code and kcore compiled as kernel code is (Embedded Swift,
# general-purpose registers only, no allocation), linked in the upper half
# with the entry assembly. `run.sh` executes the image on QEMU and
# `../check-stack-depth.sh` holds it to the section 8.3 stack budget.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
out=$1

. "$here/../compile-queue.sh"

aarch64_swiftq_compile clang --target=aarch64-none-elf -c "$here/Boot.S" -o "$out/Boot.o"
aarch64_swiftq_compile clang --target=aarch64-none-elf -c \
  "$root/Sources/TarwinArchAarch64Asm/Entry.S" -o "$out/Entry.o"
aarch64_swiftq_compile clang --target=aarch64-none-elf -c \
  "$root/Sources/TarwinArchAarch64Asm/Memory.S" -o "$out/Memory.o"

# The image's text is mapped as guarded pages, so every indirect-branch
# target needs its landing pad: -mbranch-protection=standard.
object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  aarch64_swiftq_compile swiftc -wmo -parse-as-library -target aarch64-none-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -mgeneral-regs-only -Xcc -mbranch-protection=standard \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -module-name "$module" "$@" -c -o "$out/$module.o"
}
object KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" \
  "$kcore"/Sources/KCore/*.swift
object TarwinArchAarch64 -I "$out" -emit-module \
  -emit-module-path "$out/TarwinArchAarch64.swiftmodule" \
  "$root"/Sources/TarwinArchAarch64/*.swift
object FirmwareIdleProbe -I "$out" "$here/Probe.swift"

# Linked in the upper half, loaded at physical addresses (section 6.6), above
# the megabyte at the start of RAM where QEMU puts the device tree: the entry
# point is the physical address of _start. Text, constants and data are
# on separate 16 KiB pages so each gets its own permissions.
cat >"$out/layout.ld" <<'LAYOUT'
OFFSET = 0xffff800000000000;
ENTRY(probe_physical_start)
SECTIONS {
  . = OFFSET + 0x40200000;
  probe_text_start = .;
  .text : AT(ADDR(.text) - OFFSET) { KEEP(*(.text.boot)) *(.text*) }
  . = ALIGN(16384);
  probe_rodata_start = .;
  .rodata : AT(ADDR(.rodata) - OFFSET) { *(.rodata*) *(.srodata*) }
  . = ALIGN(16384);
  probe_data_start = .;
  .data : AT(ADDR(.data) - OFFSET) { *(.data*) *(.got*) }
  .bss : AT(ADDR(.bss) - OFFSET) { *(.bss*) *(COMMON) }
  . = ALIGN(16384);
  probe_image_end = .;
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note*) *(.eh_frame*) }
}
probe_physical_start = _start - OFFSET;
LAYOUT

aarch64_swiftq_compile ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/FirmwareIdleProbe.o" \
  "$out/TarwinArchAarch64.o" "$out/KCore.o" "$out/Entry.o" "$out/Memory.o" \
  --defsym=tarwin_kernel_bootstrap=probe_fail \
  --defsym=tarwin_kernel_secondary_bootstrap=probe_fail \
  --defsym=tarwin_kernel_thread_exit=probe_fail \
  --defsym=tarwin_aarch64_exception_dispatch=probe_fail \
  --defsym=tarwin_aarch64_thread_work=probe_fail \
  -o "$out/firmware-idle-probe.elf"

# QEMU answers PSCI calls itself unless the machine has firmware. A two
# instruction reset stub in the boot flash is that firmware: it jumps to the
# image, whose EL3 code then is the only PSCI implementation there is.
cat >"$out/reset.S" <<'RESET'
.globl _reset
_reset:
    ldr x0, =0x40200000
    br x0
RESET
aarch64_swiftq_compile clang --target=aarch64-none-elf -c "$out/reset.S" -o "$out/reset.o"
aarch64_swiftq_compile llvm-objcopy -O binary "$out/reset.o" "$out/reset.bin"
