#!/bin/sh
# Execute Tarwin's aarch64 translation code on QEMU's page-table walker: the
# kernel root, 32 MiB direct-map blocks, the MMU-enable transition and live
# table edits, all built by the package's Swift code compiled as kernel code
# is.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

clang --target=aarch64-none-elf -c "$here/Boot.S" -o "$out/Boot.o"
clang --target=aarch64-none-elf -c \
  "$root/Sources/TarwinArchAarch64Asm/Entry.S" -o "$out/Entry.o"
clang --target=aarch64-none-elf -c \
  "$root/Sources/TarwinArchAarch64Asm/Memory.S" -o "$out/Memory.o"

# The image's text is mapped as guarded pages, so every indirect-branch
# target needs its landing pad: -mbranch-protection=standard.
object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  nice -n 10 swiftc -wmo -parse-as-library -target aarch64-none-none-elf \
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
object LiveTranslationProbe -I "$out" "$here/Probe.swift"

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

ld.lld --gc-sections -T "$out/layout.ld" "$out/Boot.o" "$out/LiveTranslationProbe.o" \
  "$out/TarwinArchAarch64.o" "$out/KCore.o" "$out/Entry.o" "$out/Memory.o" \
  --defsym=tarwin_kernel_bootstrap=probe_fail \
  --defsym=tarwin_kernel_secondary_bootstrap=probe_fail \
  --defsym=tarwin_kernel_thread_exit=probe_fail \
  --defsym=tarwin_aarch64_exception_dispatch=probe_fail \
  -o "$out/live-translation-probe.elf"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/live-translation-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu live-translation probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-LIVE-TRANSLATION' "$out/qemu.log" >/dev/null

echo "aarch64 live translation: kernel root, direct map, MMU enable and live edits passed"
