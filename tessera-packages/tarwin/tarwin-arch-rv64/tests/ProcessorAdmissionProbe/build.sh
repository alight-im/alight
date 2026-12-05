#!/bin/sh
# Build the processor-admission probe into the directory given: the image is
# the package's Swift code and kcore compiled as kernel code is (Embedded
# Swift, integer registers only, landing pads, no allocation) linked flat at
# the address QEMU's virt machine jumps to, with the entry assembly. The
# probe never enables translation: the device tree, the image and the UART
# are all at the physical addresses the machine description gives them.
# `run.sh` executes the image on QEMU under OpenSBI.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../rv64-clang.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
out=$1

"$clang" --target=riscv64-unknown-elf -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -march=rv64imafdcv_zicsr_zicfilp1p0 \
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
object ProcessorAdmissionProbe -I "$out" "$here/Probe.swift"

cat >"$out/layout.ld" <<'LAYOUT'
ENTRY(_start)
SECTIONS {
  . = 0x80200000;
  .text : { KEEP(*(.text.boot)) *(.text*) }
  .rodata : { *(.rodata*) *(.srodata*) }
  .data : { *(.data*) *(.sdata*) *(.got*) }
  .bss : { *(.sbss*) *(.bss*) *(COMMON) }
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note.GNU-stack) *(.eh_frame*) *(.riscv.attributes) }
}
LAYOUT

ld.lld --gc-sections -T "$out/layout.ld" \
  "$out/Boot.o" "$out/ProcessorAdmissionProbe.o" \
  "$out/TarwinArchRv64.o" "$out/KCore.o" "$out/Entry.o" "$out/Memory.o" \
  -o "$out/processor-admission-probe.elf"
