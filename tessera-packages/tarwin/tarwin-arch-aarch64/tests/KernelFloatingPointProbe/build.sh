#!/bin/sh
# Build the kernel floating-point probe image into the directory given: the package's
# Swift code and kcore compiled as kernel code is (Embedded Swift,
# general-purpose registers only, no allocation), linked with the entry
# assembly at the address QEMU's virt machine loads a kernel.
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
object KernelFloatingPointProbe -I "$out" "$here/Probe.swift"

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

# The probe boots by itself, has one thread and asks for no thread work.
aarch64_swiftq_compile ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/KernelFloatingPointProbe.o" \
  "$out/TarwinArchAarch64.o" "$out/KCore.o" "$out/Entry.o" "$out/Memory.o" \
  --defsym=tarwin_kernel_bootstrap=probe_fail \
  --defsym=tarwin_kernel_secondary_bootstrap=probe_fail \
  --defsym=tarwin_kernel_thread_exit=probe_fail \
  --defsym=tarwin_aarch64_thread_work=probe_fail \
  -o "$out/kernel-fp-probe.elf"

# What may name a vector register in this image: the entry routines, and the
# harness routines of Boot.S that stand for kernel vector code.
{
  cat "$root/Sources/TarwinArchAarch64Asm/floating-point.symbols"
  printf '%s\n' probe_vector_load probe_vector_check probe_fpcr probe_fpsr probe_vector_soak
} >"$out/allowed.symbols"
