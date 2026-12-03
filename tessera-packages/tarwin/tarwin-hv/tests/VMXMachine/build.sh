#!/bin/sh
# Build the VMX machine monitor: build.sh <output directory>
# Leaves monitor.elf there. Needs a Swift toolchain with Embedded Swift for
# x86_64-unknown-none-elf (SWIFT_TOOLCHAIN, or swiftc on PATH).
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
hv=$(cd "$here/../.." && pwd)
out=$1
if [ -n "${SWIFT_TOOLCHAIN:-}" ]; then
  tc=$SWIFT_TOOLCHAIN
else
  swiftc_path=$(command -v swiftc) || {
    echo 'swiftc is not on PATH; set SWIFT_TOOLCHAIN to a toolchain bin directory' >&2
    exit 2
  }
  tc=$(CDPATH= cd -- "$(dirname -- "$swiftc_path")" && pwd)
fi
arch=x86_64-unknown-none-elf
"$tc/clang" -target "$arch" -ffreestanding -c "$here/Boot.S" -o "$out/Boot.o"
"$tc/clang" -target "$arch" -ffreestanding -c \
  "$hv/../tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
"$tc/clang" -target "$arch" -ffreestanding -fno-builtin -mno-red-zone -mno-sse -O2 -c \
  "$hv/tests/DebugGuest/CompilerRuntime.c" -o "$out/CompilerRuntime.o"
set -- -target "$arch" -wmo -O -parse-as-library -enable-experimental-feature Embedded \
  -enable-builtin-module -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
  -Xcc -mno-red-zone -Xcc -mno-sse -Xcc -mno-sse2
for module in TarwinABI TarwinSyscall; do
  "$tc/swiftc" "$@" -module-name "$module" -I "$out" -emit-module \
    -emit-module-path "$out/$module.swiftmodule" \
    -c "$hv/../tarwin-syscall/Sources/$module/"*.swift -o "$out/$module.o"
done
"$tc/swiftc" "$@" -module-name VMXMachineMonitor -I "$out" -c "$hv/Sources/TarwinHV/"*.swift \
  "$here/Runtime.swift" "$here/Monitor.swift" -o "$out/Monitor.o"
"$tc/ld.lld" -T "$here/monitor.ld" --gc-sections -o "$out/monitor.elf" \
  "$out/Boot.o" "$out/Entry.o" "$out/CompilerRuntime.o" "$out/TarwinABI.o" "$out/TarwinSyscall.o" "$out/Monitor.o"
