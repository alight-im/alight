#!/bin/sh
# Build the live recovery probe for one machine (QEMU's `virt`, aarch64 or
# rv64, or QEMU's q35 for x64) into the directory given: TarwinPanicRecovery
# and every kernel module it joins, compiled as `../check-embedded.sh`
# compiles them (Embedded Swift, no allocation), the probe's composition,
# and the machine's entry assembly, linked into `live-recovery-probe.elf`.
# The aarch64 image is loaded 2 MiB into the machine's RAM; the rv64 one at
# its start, as the machine's firmware; the x64 one is the machine's
# firmware, a ROM whose reset code copies the probe into RAM.
#
#   build.sh <aarch64|x64|rv64> <directory>
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tarwin=$(CDPATH= cd -- "$here/../../.." && pwd)
compiler=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
tools=$(dirname -- "$compiler")
arch=${1:-}
out=${2:-}

case $arch in
  aarch64)
    target=aarch64-none-none-elf; asmtarget=aarch64-none-elf; asmflags=
    base=0x40200000
    archflags="-Xcc -mgeneral-regs-only" ;;
  x64)
    # Nothing interrupts the program, but the red zone is no place for data
    # a trap would overwrite, so it stays off as kernel code keeps it.
    target=x86_64-unknown-none-elf; asmtarget=x86_64-none-elf; asmflags=
    archflags="-Xcc -mno-red-zone" ;;
  rv64)
    # The image is linked at 2 GiB.
    target=riscv64-none-none-eabi; asmtarget=riscv64-unknown-elf
    asmflags="-march=rv64gc -mabi=lp64 -mno-relax"
    base=0x80000000
    archflags="-Xcc -mcmodel=medany" ;;
  *) echo "usage: build.sh <aarch64|x64|rv64> <directory>" >&2; exit 2 ;;
esac
[ -d "$out" ] || { echo "usage: build.sh <aarch64|x64|rv64> <directory>" >&2; exit 2; }

# The probe supplies no stack guard.
EMBEDDED_SWIFTFLAGS="$archflags -Xfrontend -disable-stack-protector"
. "$here/../embedded-modules.sh"
dir=$out
compile_recovery_modules

# shellcheck disable=SC2086
"$tools/clang" --target="$asmtarget" $asmflags -c "$here/$arch/Boot.S" -o "$out/Boot.o"
# shellcheck disable=SC2086
nice -n 10 "$compiler" \
    -target "$target" -wmo -Osize -no-allocations -parse-as-library \
    -enable-experimental-feature Embedded \
    -enable-experimental-feature Extern \
    -Xfrontend -function-sections $EMBEDDED_SWIFTFLAGS \
    -I "$out" -module-name LiveRecoveryProbe \
    -c "$here/Probe.swift" "$here/Bare.swift" "$here/$arch/Machine.swift" -o "$out/LiveRecoveryProbe.o"

if [ "$arch" != x64 ]; then
cat >"$out/layout.ld" <<LAYOUT
ENTRY(_start)
SECTIONS {
  . = $base;
  .text : { KEEP(*(.text.boot)) *(.text*) }
  .rodata : { *(.rodata*) *(.srodata*) }
  . = ALIGN(4096);
  .data : { *(.data*) *(.sdata*) *(.got*) }
  . = ALIGN(16);
  probe_bss_start = .;
  .bss : { *(.bss*) *(.sbss*) *(COMMON) }
  . = ALIGN(16);
  probe_bss_end = .;
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note*) *(.eh_frame*) }
}
LAYOUT
else
# x64: the probe runs from RAM at 1 MiB; `.reset` is the last page below
# 4 GiB, where the processor starts. `probe_image_words` ends on a page, so
# the reset page's copy is whole words.
cat >"$out/layout.ld" <<'LAYOUT'
ENTRY(_start32)
SECTIONS {
  . = 0x100000;
  .text : { KEEP(*(.text.boot)) *(.text*) }
  .rodata : { *(.rodata*) }
  . = ALIGN(4096);
  .data : { *(.data*) *(.got*) }
  . = ALIGN(4096);
  probe_image_words = (. - 0x100000) / 4;
  probe_bss_start = .;
  .bss : { *(.bss*) *(COMMON) }
  . = ALIGN(4096);
  probe_bss_end = .;
  .reset 0xfffff000 : { KEEP(*(.reset)) }
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note*) *(.eh_frame*) }
}
LAYOUT
fi
# Every symbol is resolved: nothing the program needs is left to a kernel
# that is not there.
# shellcheck disable=SC2086
"$tools/ld.lld" --gc-sections -z max-page-size=4096 -T "$out/layout.ld" "$out/Boot.o" "$out/LiveRecoveryProbe.o" \
    $objects -o "$out/live-recovery-probe.elf"
[ "$arch" != x64 ] || {
  # The firmware image: 4 MiB ending at 4 GiB, the probe's loaded bytes at
  # its start and the reset page at its end.
  "$tools/llvm-objcopy" -O binary -j .text -j .rodata -j .data \
    "$out/live-recovery-probe.elf" "$out/image.bin"
  "$tools/llvm-objcopy" -O binary -j .reset "$out/live-recovery-probe.elf" "$out/reset.bin"
  image=$(wc -c <"$out/image.bin")
  reset=$(wc -c <"$out/reset.bin")
  if [ "$reset" -ne 4096 ] || [ "$image" -gt $((0x400000 - 4096)) ]; then
    echo "the probe does not fit its firmware image ($image bytes, reset page $reset)" >&2; exit 1
  fi
  dd if=/dev/zero of="$out/live-recovery-probe.rom" bs=4096 count=1024 2>/dev/null
  dd if="$out/image.bin" of="$out/live-recovery-probe.rom" conv=notrunc 2>/dev/null
  dd if="$out/reset.bin" of="$out/live-recovery-probe.rom" bs=4096 seek=1023 conv=notrunc 2>/dev/null
}
