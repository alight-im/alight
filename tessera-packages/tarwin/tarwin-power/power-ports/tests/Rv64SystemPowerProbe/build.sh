#!/bin/sh
# Build the rv64 terminal-power-port probe images into the directory given:
# the power port, the packages under it and kcore compiled as kernel code is
# (Embedded Swift, integer registers only, landing pads, no allocation),
# linked at the physical kernel address with this directory's boot harness.
# The machine-mode firmware stand-in is this directory's SRST machine. One
# image ends in shutdown and one in cold reboot; `run.sh` executes both.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ports=$(CDPATH= cd -- "$here/../.." && pwd)
tarwin=$(CDPATH= cd -- "$ports/../.." && pwd)
arch=$tarwin/tarwin-arch-rv64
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

cat >"$out/embedded-check.swift" <<'SWIFT'
@_cdecl("embedded_check")
func embeddedCheck() -> Int { 1 }
SWIFT
if ! queued "$compiler" -target riscv64-none-none-eabi -parse-as-library \
  -enable-experimental-feature Embedded -enable-experimental-feature Extern \
  -wmo -Osize -no-allocations -c "$out/embedded-check.swift" \
  -o "$out/embedded-check.o" 2>"$out/embedded-check.log"; then
  cat "$out/embedded-check.log" >&2
  echo "$compiler cannot compile Embedded Swift for riscv64-none-none-eabi;" >&2
  echo "set EMBEDDED_SWIFTC to a swift.org toolchain compiler" >&2
  exit 2
fi
rm -f "$out/embedded-check.swift" "$out/embedded-check.o" "$out/embedded-check.log"

queued "$clang" --target=riscv64-unknown-elf -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -march=rv64imac_zicsr_zicfilp1p0 \
  -c "$here/Boot.S" -o "$out/Boot.o"
queued "$clang" --target=riscv64-unknown-elf -march=rv64imafdc -mabi=lp64 -mno-relax \
  -c "$here/Firmware.S" -o "$out/Firmware.o"
queued "$lld" -e _start -Ttext=0x80000000 "$out/Firmware.o" -o "$out/firmware.elf"
queued "$clang" --target=riscv64-unknown-elf -march=rv64imafdc -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -c \
  "$arch/Sources/TarwinArchRv64Asm/Entry.S" -o "$out/Entry.o"
queued "$clang" --target=riscv64-unknown-elf -march=rv64i -mabi=lp64 -mno-relax \
  -menable-experimental-extensions -c \
  "$arch/Sources/TarwinArchRv64Asm/Memory.S" -o "$out/Memory.o"
queued "$clang" --target=riscv64-unknown-elf -march=rv64i -mabi=lp64 -mno-relax \
  -c "$ports/Sources/TarwinPowerPortsRv64Asm/Performance.S" -o "$out/TarwinPowerPortsRv64Asm.o"

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  queued "$compiler" -wmo -parse-as-library -target riscv64-none-none-eabi \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -march=rv64imac_zicsr_zicfilp1p0 -Xcc -mabi=lp64 \
    -Xcc -menable-experimental-extensions -Xcc -fcf-protection=branch \
    -Xcc -mcmodel=medany -Xllvm -enable-machine-outliner=never \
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
library TarwinArchRv64 "$arch/Sources/TarwinArchRv64"
library TarwinPowerPorts "$ports/Sources/TarwinPowerPorts"
object Rv64SystemPowerOffProbe "$here/Probe.swift"
object Rv64SystemPowerRestartProbe -D TERMINAL_RESTART "$here/Probe.swift"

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

# The probe boots by itself, starts no other hart, has no threads and takes
# no exception. The architecture entry object contains kernel upcalls nothing
# here reaches; direct them at the harness failure exit to satisfy the link.
link_probe() { # probe object, output ELF
  queued "$lld" --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$1" \
    "$out/TarwinPowerPorts.o" "$out/TarwinPower.o" "$out/TarwinSched.o" "$out/TarwinTime.o" \
    "$out/TarwinArchRv64.o" "$out/KCore.o" "$out/Entry.o" "$out/Memory.o" \
    "$out/TarwinPowerPortsRv64Asm.o" \
    --defsym=tarwin_kernel_bootstrap=probe_fail \
    --defsym=tarwin_rv64_exception_dispatch=probe_fail \
    --defsym=tarwin_rv64_thread_work=probe_fail \
    -o "$2"
}
link_probe "$out/Rv64SystemPowerOffProbe.o" "$out/rv64-system-power-off-probe.elf"
link_probe "$out/Rv64SystemPowerRestartProbe.o" "$out/rv64-system-power-restart-probe.elf"
