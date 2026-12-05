#!/bin/sh
# Build the remapped-interrupt probe image into the directory given: the
# package's Swift code and kcore compiled as kernel code is (Embedded Swift,
# general-purpose registers only, no red zone, landing pads, no allocation),
# linked in the upper half with the entry assembly. `run.sh` executes the
# image on QEMU.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
out=$1

clang --target=x86_64-unknown-elf -ffreestanding -c "$here/Boot.S" -o "$out/Boot.o"
clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Memory.S" -o "$out/Memory.o"

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  nice -n 10 swiftc -wmo -parse-as-library -target x86_64-unknown-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone \
    -Xcc -fcf-protection=full \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -module-name "$module" "$@" -c -o "$out/$module.o"
}
object KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" \
  "$kcore"/Sources/KCore/*.swift
object TarwinArchX64 -I "$out" -emit-module \
  -emit-module-path "$out/TarwinArchX64.swiftmodule" \
  "$root"/Sources/TarwinArchX64/*.swift
object RemappedInterruptProbe -I "$out" "$here/Probe.swift"

ld.lld --gc-sections -T "$here/probe.ld" "$out/Boot.o" "$out/RemappedInterruptProbe.o" \
  "$out/TarwinArchX64.o" "$out/KCore.o" "$out/Entry.o" "$out/Memory.o" \
  --defsym=tarwin_kernel_bootstrap=probe_fail \
  --defsym=tarwin_kernel_thread_exit=probe_fail \
  -o "$out/remapped-interrupt-probe.elf"
