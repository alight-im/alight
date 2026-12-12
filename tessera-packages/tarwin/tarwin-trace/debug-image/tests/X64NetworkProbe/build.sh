#!/bin/sh
# Build the x64 debug network probe image into the directory given: the
# wire and driver parts of the debug image compiled as kernel code is
# (Embedded Swift, no allocation), linked with the entry assembly in the
# upper half at the physical addresses QEMU's PVH entry loads them.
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

queued "$clang" --target=x86_64-unknown-elf -ffreestanding \
  -c "$here/Boot.S" -o "$out/Boot.o"

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  queued "$compiler" -wmo -parse-as-library -target x86_64-unknown-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations \
    -Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone \
    -Xcc -fcf-protection=full \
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

# Linked in the upper half, loaded at physical addresses: the PVH note
# names the physical address of _start. Text, constants and data are on
# separate 4 KiB pages so each gets its own permissions.
cat >"$out/layout.ld" <<'LAYOUT'
OFFSET = 0xffff800000000000;
ENTRY(probe_physical_start)
PHDRS { text PT_LOAD FLAGS(5); rodata PT_LOAD FLAGS(4); data PT_LOAD FLAGS(6); note PT_NOTE FLAGS(4); }
SECTIONS {
  . = OFFSET + 0x100000;
  probe_text_start = .;
  .text : AT(ADDR(.text) - OFFSET) { KEEP(*(.text.boot)) *(.text*) } :text
  . = ALIGN(4096);
  probe_rodata_start = .;
  .note.Xen : AT(ADDR(.note.Xen) - OFFSET) { KEEP(*(.note.Xen)) } :rodata :note
  .rodata : AT(ADDR(.rodata) - OFFSET) { *(.rodata*) } :rodata
  . = ALIGN(4096);
  probe_data_start = .;
  .data : AT(ADDR(.data) - OFFSET) { *(.data*) *(.got*) } :data
  .bss : AT(ADDR(.bss) - OFFSET) { *(.bss*) *(COMMON) } :data
  . = ALIGN(4096);
  probe_image_end = .;
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note.GNU-stack) *(.eh_frame*) }
}
probe_physical_start = _start - OFFSET;
LAYOUT

queued "$lld" --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/NetworkProbe.o" \
  "$out/TarwinDebugImage.o" -o "$out/network-probe.elf"
