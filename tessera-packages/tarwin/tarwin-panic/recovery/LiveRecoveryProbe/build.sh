#!/bin/sh
# Build the live recovery probe for one machine (QEMU's `virt`, aarch64 or
# rv64) into the directory given: TarwinPanicRecovery and every kernel module
# it joins, compiled as `../check-embedded.sh` compiles them (Embedded Swift,
# no allocation), the probe's composition, and the machine's entry assembly,
# linked into `live-recovery-probe.elf`. The aarch64 image is loaded 2 MiB
# into the machine's RAM; the rv64 one at its start, as the machine's
# firmware.
#
#   build.sh <aarch64|rv64> <directory>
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
  rv64)
    # The image is linked at 2 GiB.
    target=riscv64-none-none-eabi; asmtarget=riscv64-unknown-elf
    asmflags="-march=rv64gc -mabi=lp64 -mno-relax"
    base=0x80000000
    archflags="-Xcc -mcmodel=medany" ;;
  *) echo "usage: build.sh <aarch64|rv64> <directory>" >&2; exit 2 ;;
esac
[ -d "$out" ] || { echo "usage: build.sh <aarch64|rv64> <directory>" >&2; exit 2; }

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
# Every symbol is resolved: nothing the program needs is left to a kernel
# that is not there.
# shellcheck disable=SC2086
"$tools/ld.lld" --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/LiveRecoveryProbe.o" \
    $objects -o "$out/live-recovery-probe.elf"
