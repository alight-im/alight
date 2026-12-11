#!/bin/sh
# Build the system-reset probe image into the directory given: the bare-metal
# harness linked with the architecture package's entry assembly at the address
# QEMU's virt machine loads a kernel. The probe is assembly-only so the
# terminal machine transitions can run even on a host whose Swift toolchain
# does not carry the Embedded aarch64 standard library; the production Swift
# operand encoder/decoder is covered by the package's host tests.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$1

. "$here/../compile-queue.sh"

aarch64_swiftq_compile clang --target=aarch64-none-elf -c "$here/Boot.S" -o "$out/Boot.o"
aarch64_swiftq_compile clang --target=aarch64-none-elf -c \
  "$root/Sources/TarwinArchAarch64Asm/Entry.S" -o "$out/Entry.o"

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

# The probe uses only the PSCI conduit and cache-line publication primitive,
# but Entry.S is one assembly section. Satisfy the composition symbols of the
# paths the probe never enters so the link remains exact.
aarch64_swiftq_compile ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" \
  --defsym=tarwin_kernel_bootstrap=probe_fail \
  --defsym=tarwin_kernel_secondary_bootstrap=probe_fail \
  --defsym=tarwin_kernel_thread_exit=probe_fail \
  --defsym=tarwin_aarch64_exception_dispatch=probe_fail \
  --defsym=tarwin_aarch64_thread_work=probe_fail \
  -o "$out/system-reset-probe.elf"
