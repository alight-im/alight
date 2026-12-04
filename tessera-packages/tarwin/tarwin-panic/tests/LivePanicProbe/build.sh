#!/bin/sh
# Build the live panic probe for one machine (aarch64: QEMU's sbsa-ref; x64:
# QEMU's q35; rv64: QEMU's virt) into the directory given: this package, kcore, the panic-record
# half of tarwin-trace and the stack protector's runtime of tarwin-security
# compiled as kernel code is (Embedded Swift, no allocation), linked with
# the machine's entry assembly. The aarch64 and rv64 images are loaded at the
# start of the machine's RAM (the rv64 one as the machine's firmware); the
# x64 image is the machine's firmware, a ROM whose reset code copies the
# probe into RAM.
#
#   build.sh <aarch64|x64|rv64> <directory>
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
trace=$(CDPATH= cd -- "$root/../tarwin-trace/Sources/TarwinTrace" && pwd)
security=$(CDPATH= cd -- "$root/../tarwin-security" && pwd)
arch=$1
out=$2

case $arch in
  aarch64)
    target=aarch64-none-none-elf; asmtarget=aarch64-none-elf
    archflags="-Xcc -mgeneral-regs-only" ;;
  x64)
    # The interrupt frame saves the vector state, so compiled Swift may use
    # it for copies as it does by default on this target.
    target=x86_64-unknown-none-elf; asmtarget=x86_64-none-elf
    archflags="-Xcc -mno-red-zone" ;;
  rv64)
    # The image is linked above 2 GiB.
    target=riscv64-none-none-eabi; asmtarget=riscv64-unknown-elf
    archflags="-Xcc -mcmodel=medany"; asmflags="-march=rv64gc -mabi=lp64 -mno-relax" ;;
  *) echo "usage: build.sh <aarch64|x64|rv64> <directory>" >&2; exit 2 ;;
esac

# shellcheck disable=SC2086
clang --target="$asmtarget" ${asmflags:-} -c "$here/$arch/Boot.S" -o "$out/Boot.o"

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  # shellcheck disable=SC2086
  nice -n 10 swiftc -wmo -parse-as-library -target "$target" \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations $archflags \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -module-name "$module" "$@" -c -o "$out/$module.o"
}
object KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" \
  "$kcore"/Sources/KCore/*.swift
object TarwinPanic -I "$out" -emit-module -emit-module-path "$out/TarwinPanic.swiftmodule" \
  "$root"/Sources/TarwinPanic/*.swift
# The section 28.4 record writer, its validator and boot-time collection,
# and what a record's tails are read from: the kernel log, the per-CPU trace
# rings and their events. These files of the trace package import no other
# package; the rest of it (object authority, system calls) is not part of a
# panic.
object TarwinTrace -emit-module -emit-module-path "$out/TarwinTrace.swiftmodule" \
  "$trace/Panic.swift" "$trace/PanicCapture.swift" "$trace/Recovery.swift" \
  "$trace/Diagnostics.swift" "$trace/DiagnosticReport.swift" "$trace/KernelLog.swift" \
  "$trace/LogMemory.swift" "$trace/Rings.swift" "$trace/RingMemory.swift" \
  "$trace/KernelEvents.swift" "$trace/PanicTails.swift" "$trace/CrashReport.swift"
object TarwinPanicEntry -I "$out" -emit-module \
  -emit-module-path "$out/TarwinPanicEntry.swiftmodule" "$root"/Sources/TarwinPanicEntry/*.swift
object TarwinWatchdogEntry -I "$out" -emit-module \
  -emit-module-path "$out/TarwinWatchdogEntry.swiftmodule" "$root"/Sources/TarwinWatchdogEntry/*.swift
# What joins the two: the record of the capture area, the kernel log and
# the trace rings (the `record` package of this one).
object TarwinPanicRecord -I "$out" -emit-module \
  -emit-module-path "$out/TarwinPanicRecord.swiftmodule" \
  "$root"/record/Sources/TarwinPanicRecord/*.swift
# The kernel's stack guard and `__stack_chk_fail` (tarwin-security), which
# calls the panic entry.
object TarwinSecurity -emit-module -emit-module-path "$out/TarwinSecurity.swiftmodule" \
  "$security"/Sources/TarwinSecurity/*.swift "$security/stack-protector/StackProtectorRuntime.swift"
# One frame compiled the way kernel frames are, with the stack protector on.
# The rest of the probe is not: its boot routine is live while the guard is
# installed, and its interrupt and panic paths must not depend on it.
# shellcheck disable=SC2086
nice -n 10 swiftc -wmo -parse-as-library -target "$target" \
  -enable-experimental-feature Embedded -Osize -no-allocations $archflags \
  -Xfrontend -function-sections -module-name ProtectedFrame \
  -emit-module -emit-module-path "$out/ProtectedFrame.swiftmodule" \
  "$here/ProtectedFrame.swift" -c -o "$out/ProtectedFrame.o"
llvm-nm --undefined-only "$out/ProtectedFrame.o" | grep -q ' __stack_chk_fail$' || {
  echo "the protected frame was compiled without a stack guard check" >&2; exit 1; }
object LivePanicProbe -I "$out" "$here/Probe.swift" "$here/$arch/Machine.swift"

objects="$out/Boot.o $out/LivePanicProbe.o $out/TarwinWatchdogEntry.o $out/TarwinPanicEntry.o
  $out/TarwinPanicRecord.o $out/TarwinPanic.o $out/TarwinSecurity.o $out/ProtectedFrame.o $out/TarwinTrace.o $out/KCore.o"

if [ "$arch" != x64 ]; then
  if [ "$arch" = aarch64 ]; then base=0x10000000000; else base=0x80000000; fi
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
  # shellcheck disable=SC2086
  ld.lld --gc-sections -T "$out/layout.ld" $objects -o "$out/live-panic-probe.elf"
  exit 0
fi

# x64: the probe runs from RAM at 1 MiB; `.reset` is the last page below
# 4 GiB, where the processor starts.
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
# shellcheck disable=SC2086
ld.lld --gc-sections -z max-page-size=4096 -T "$out/layout.ld" $objects \
  -o "$out/live-panic-probe.elf"

# The firmware image: 2 MiB ending at 4 GiB, the probe's loaded bytes at its
# start and the reset page at its end.
llvm-objcopy -O binary -j .text -j .rodata -j .data "$out/live-panic-probe.elf" "$out/image.bin"
llvm-objcopy -O binary -j .reset "$out/live-panic-probe.elf" "$out/reset.bin"
image=$(wc -c <"$out/image.bin")
reset=$(wc -c <"$out/reset.bin")
if [ "$reset" -ne 4096 ] || [ "$image" -gt $((0x200000 - 4096)) ]; then
  echo "the probe does not fit its firmware image ($image bytes, reset page $reset)" >&2; exit 1
fi
dd if=/dev/zero of="$out/live-panic-probe.rom" bs=4096 count=512 2>/dev/null
dd if="$out/image.bin" of="$out/live-panic-probe.rom" conv=notrunc 2>/dev/null
dd if="$out/reset.bin" of="$out/live-panic-probe.rom" bs=4096 seek=511 conv=notrunc 2>/dev/null
