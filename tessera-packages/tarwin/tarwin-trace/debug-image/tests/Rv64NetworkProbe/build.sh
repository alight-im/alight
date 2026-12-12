#!/bin/sh
# Build the rv64 debug network probe image into the directory given: the
# wire and driver parts of the debug image compiled as kernel code is
# (Embedded Swift, no allocation), linked with the entry assembly at the
# address QEMU's virt machine enters a kernel its firmware loaded.
#
# EMBEDDED_SWIFTC names the swift.org toolchain compiler when the `swiftc`
# on PATH cannot build freestanding Embedded Swift; its sibling clang and
# LLD assemble and link unless EMBEDDED_CLANG or EMBEDDED_LLD say otherwise.
# Every compiler and linker invocation goes through the machine-wide queue.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/.." && pwd)
out=$1

queue=${TARWIN_SWIFTQ:-}
if [ -z "$queue" ]; then queue=$(command -v swiftq 2>/dev/null || true); fi
queued() {
  if [ -n "$queue" ]; then "$queue" run "$@"; else "$@"; fi
}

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

# The medium-anywhere code model: the image runs at the memory the machine
# loads it into, not in the bottom or top two gigabytes.
asmflags="-march=rv64gc -mabi=lp64d -mno-relax"
queued "$clang" --target=riscv64-unknown-elf $asmflags -c "$here/Boot.S" -o "$out/Boot.o"

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  # shellcheck disable=SC2086
  queued "$compiler" -wmo -parse-as-library -target riscv64-none-none-eabi \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations \
    -Xcc -march=rv64gc -Xcc -mabi=lp64d -Xcc -mcmodel=medany -Xcc -mno-relax \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -Xllvm -max-jump-table-size=0 \
    -module-name "$module" "$@" -c -o "$out/$module.o"
}

# The wire transport and its polled device driver are the part of the debug
# image this probe exercises; the remote protocol above them is not part of
# the module the probe compiles.
object TarwinDebugImage -emit-module \
  -emit-module-path "$out/TarwinDebugImage.swiftmodule" \
  "$root/Sources/TarwinDebugImage/NetworkEndpoint.swift" \
  "$root/Sources/TarwinDebugImage/NetworkWire.swift" \
  "$root/Sources/TarwinDebugImage/OutputBuffer.swift" \
  "$root/Sources/TarwinDebugImage/PolledNetwork.swift" \
  "$root/Sources/TarwinDebugImage/PolledStorage.swift" \
  "$root/Sources/TarwinDebugImage/PolledVirtioBlock.swift" \
  "$root/Sources/TarwinDebugImage/PolledVirtioNet.swift"
object NetworkProbe -I "$out" "$here/Probe.swift"

cat >"$out/layout.ld" <<'LAYOUT'
ENTRY(_start)
SECTIONS {
  . = 0x80200000;
  .text : { KEEP(*(.text.boot)) *(.text*) }
  .rodata : { *(.rodata*) *(.srodata*) }
  .data : { *(.data*) *(.sdata*) *(.got*) }
  .bss : { *(.sbss*) *(.bss*) *(COMMON) }
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note*) *(.eh_frame*) }
}
LAYOUT

queued "$lld" --no-relax --gc-sections -T "$out/layout.ld" \
  "$out/Boot.o" "$out/NetworkProbe.o" "$out/TarwinDebugImage.o" \
  -o "$out/network-probe.elf"
