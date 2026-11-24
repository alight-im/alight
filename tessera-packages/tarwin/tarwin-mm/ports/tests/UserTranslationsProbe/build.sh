#!/bin/sh
# Build the user-translations probe image into the directory given: kcore, TarwinMM,
# the aarch64 architecture package and TarwinMMPorts compiled as kernel code
# is (Embedded Swift, general-purpose registers only, no allocation), linked
# in the upper half with the entry assembly. `run.sh` executes the image.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ports=$(CDPATH= cd -- "$here/../.." && pwd)
tarwin=$(CDPATH= cd -- "$ports/../.." && pwd)
arch=$tarwin/tarwin-arch-aarch64
out=$1

clang --target=aarch64-none-elf -c "$here/Boot.S" -o "$out/Boot.o"
clang --target=aarch64-none-elf -c "$arch/Sources/TarwinArchAarch64Asm/Entry.S" -o "$out/Entry.o"
clang --target=aarch64-none-elf -c "$arch/Sources/TarwinArchAarch64Asm/Memory.S" -o "$out/Memory.o"

# The image's text is mapped as guarded pages, so every indirect-branch
# target needs its landing pad: -mbranch-protection=standard.
object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  nice -n 10 swiftc -wmo -parse-as-library -target aarch64-none-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -mgeneral-regs-only -Xcc -mbranch-protection=standard \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -I "$out" -module-name "$module" "$@" -c -o "$out/$module.o"
}
library() { # module, source directory
  object "$1" -emit-module -emit-module-path "$out/$1.swiftmodule" "$2"/*.swift
}
library KCore "$tarwin/kcore/Sources/KCore"
library TarwinMM "$ports/../Sources/TarwinMM"
library TarwinArchAarch64 "$arch/Sources/TarwinArchAarch64"
library TarwinMMPorts "$ports/Sources/TarwinMMPorts"
object UserTranslationsProbe "$here/Probe.swift"

# Linked in the upper half, loaded at physical addresses (section 6.6): the
# entry point is the physical address of _start. Text, constants and data are
# on separate 16 KiB pages so each gets its own permissions.
cat >"$out/layout.ld" <<'LAYOUT'
OFFSET = 0xffff800000000000;
ENTRY(probe_physical_start)
SECTIONS {
  . = OFFSET + 0x40080000;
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

ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/UserTranslationsProbe.o" \
  "$out/TarwinMMPorts.o" "$out/TarwinMM.o" "$out/TarwinArchAarch64.o" "$out/KCore.o" \
  "$out/Entry.o" "$out/Memory.o" \
  --defsym=tarwin_kernel_bootstrap=probe_fail \
  --defsym=tarwin_kernel_secondary_bootstrap=probe_fail \
  --defsym=tarwin_kernel_thread_exit=probe_fail \
  --defsym=tarwin_aarch64_exception_dispatch=probe_fail \
  --defsym=tarwin_aarch64_thread_work=probe_fail \
  -o "$out/user-translations-probe.elf"
