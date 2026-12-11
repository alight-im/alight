#!/bin/sh
# Build the aarch64 terminal-power-port probe images into the directory
# given: the power port, the packages under it and kcore compiled as kernel
# code is (Embedded Swift, general-purpose registers only, no allocation),
# linked with this directory's bare-metal PSCI firmware harness. One image
# ends in SYSTEM_OFF and one in SYSTEM_RESET; `run.sh` executes both on QEMU.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ports=$(CDPATH= cd -- "$here/../.." && pwd)
tarwin=$(CDPATH= cd -- "$ports/../.." && pwd)
arch=$tarwin/tarwin-arch-aarch64
kcore=$tarwin/kcore
out=$1

# Embedded Swift's freestanding standard library is in the swift.org
# toolchains, not in Xcode's compiler. EMBEDDED_SWIFTC (or SWIFTC) names the
# compiler; its sibling clang and LLD are used for assembly and linking
# unless EMBEDDED_CLANG or EMBEDDED_LLD says otherwise. Every compiler and
# linker invocation goes through the machine-wide queue.
queue=${TARWIN_SWIFTQ:-}
if [ -z "$queue" ]; then queue=$(command -v swiftq 2>/dev/null || true); fi
if [ -z "$queue" ]; then
  echo "swiftq is required for compiler invocations" >&2
  exit 2
fi
queued() { "$queue" run "$@"; }

compiler=${EMBEDDED_SWIFTC:-${SWIFTC:-swiftc}}
case $compiler in
  */*) ;;
  *) compiler=$(command -v "$compiler" 2>/dev/null || true) ;;
esac
if [ -z "$compiler" ] || [ ! -x "$compiler" ]; then
  echo "no Embedded Swift compiler; set EMBEDDED_SWIFTC" >&2
  exit 2
fi
compiler_bin=$(CDPATH= cd -- "$(dirname -- "$compiler")" && pwd)
if [ -n "${EMBEDDED_CLANG:-}" ]; then
  clang=$EMBEDDED_CLANG
elif [ -x "$compiler_bin/clang" ]; then
  clang=$compiler_bin/clang
else
  clang=clang
fi
if [ -n "${EMBEDDED_LLD:-}" ]; then
  lld=$EMBEDDED_LLD
elif [ -x "$compiler_bin/ld.lld" ]; then
  lld=$compiler_bin/ld.lld
else
  lld=ld.lld
fi
if [ -x "$compiler_bin/llvm-objcopy" ]; then
  objcopy=$compiler_bin/llvm-objcopy
else
  objcopy=llvm-objcopy
fi

cat >"$out/embedded-check.swift" <<'SWIFT'
@_cdecl("embedded_check")
func embeddedCheck() -> Int { 1 }
SWIFT
if ! queued "$compiler" -target aarch64-none-none-elf -parse-as-library \
  -enable-experimental-feature Embedded -enable-experimental-feature Extern \
  -wmo -Osize -no-allocations -c "$out/embedded-check.swift" \
  -o "$out/embedded-check.o" 2>"$out/embedded-check.log"; then
  cat "$out/embedded-check.log" >&2
  echo "$compiler cannot compile Embedded Swift for aarch64-none-none-elf;" >&2
  echo "set EMBEDDED_SWIFTC to a swift.org toolchain compiler" >&2
  exit 2
fi
rm -f "$out/embedded-check.swift" "$out/embedded-check.o" "$out/embedded-check.log"

queued "$clang" --target=aarch64-none-elf -c "$here/Boot.S" -o "$out/Boot.o"
queued "$clang" --target=aarch64-none-elf -c \
  "$arch/Sources/TarwinArchAarch64Asm/Entry.S" -o "$out/Entry.o"
queued "$clang" --target=aarch64-none-elf -c \
  "$arch/Sources/TarwinArchAarch64Asm/Memory.S" -o "$out/Memory.o"

# The image's text is not built for virtual-memory execution here, but the
# branch-protection and general-register constraints are the kernel's.
object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  queued "$compiler" -wmo -parse-as-library -target aarch64-none-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -mgeneral-regs-only -Xcc -mbranch-protection=standard \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -I "$out" -module-name "$module" "$@" -c -o "$out/$module.o"
}
library() { # module, source directory
  object "$1" -emit-module -emit-module-path "$out/$1.swiftmodule" "$2"/*.swift
}
library KCore "$kcore/Sources/KCore"
library TarwinTime "$tarwin/tarwin-time/Sources/TarwinTime"
library TarwinSched "$tarwin/tarwin-sched/Sources/TarwinSched"
library TarwinPower "$tarwin/tarwin-power/Sources/TarwinPower"
library TarwinArchAarch64 "$arch/Sources/TarwinArchAarch64"
library TarwinPowerPorts "$ports/Sources/TarwinPowerPorts"
object Aarch64SystemPowerOffProbe "$here/Probe.swift"
object Aarch64SystemPowerRestartProbe -D TERMINAL_RESTART "$here/Probe.swift"

cat >"$out/layout.ld" <<'LAYOUT'
ENTRY(_start)
SECTIONS {
  . = 0x40200000;
  .text : { KEEP(*(.text.boot)) *(.text*) }
  .rodata : { *(.rodata*) *(.srodata*) }
  .data : { *(.data*) *(.got*) }
  .bss : { *(.bss*) *(COMMON) }
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note*) *(.eh_frame*) }
}
LAYOUT

# The probe boots by itself, starts no other CPU, has no threads and takes
# no exception. The architecture entry object contains kernel upcalls nothing
# here reaches; direct them at the harness failure exit to satisfy the link.
link_probe() { # probe object, output ELF
  queued "$lld" --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$1" \
    "$out/TarwinPowerPorts.o" "$out/TarwinPower.o" "$out/TarwinSched.o" "$out/TarwinTime.o" \
    "$out/TarwinArchAarch64.o" "$out/KCore.o" "$out/Entry.o" "$out/Memory.o" \
    --defsym=tarwin_kernel_bootstrap=probe_fail \
    --defsym=tarwin_kernel_secondary_bootstrap=probe_fail \
    --defsym=tarwin_kernel_thread_exit=probe_fail \
    --defsym=tarwin_aarch64_exception_dispatch=probe_fail \
    --defsym=tarwin_aarch64_thread_work=probe_fail \
    -o "$2"
}
link_probe "$out/Aarch64SystemPowerOffProbe.o" "$out/aarch64-system-power-off-probe.elf"
link_probe "$out/Aarch64SystemPowerRestartProbe.o" "$out/aarch64-system-power-restart-probe.elf"

# QEMU answers secure monitor calls itself unless the machine has firmware.
# A two instruction reset stub in the boot flash is that firmware: it jumps
# to the image, whose EL3 stand-in then is the only firmware there is.
cat >"$out/reset.S" <<'RESET'
.globl _reset
_reset:
    ldr x0, =0x40200000
    br x0
RESET
queued "$clang" --target=aarch64-none-elf -c "$out/reset.S" -o "$out/reset.o"
"$objcopy" -O binary "$out/reset.o" "$out/reset.bin"
