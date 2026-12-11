#!/bin/sh
# Compile the x64 port in the kernel's freestanding no-allocation Embedded
# Swift mode. Hosted tests exercise serializers but cannot expose accidental
# runtime-array storage behind architecture conditionals. EMBEDDED_SWIFTC
# (or SWIFTC) names the swift.org compiler whose freestanding Embedded
# library Xcode does not carry.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/compile-queue.sh"
root=$(CDPATH= cd -- "$here/.." && pwd)
out=${TMPDIR:-/tmp}/tarwin-x64-embedded.$$
trap 'rm -rf "$out"' EXIT HUP INT TERM
mkdir "$out"
target=x86_64-unknown-none-elf
flags='-wmo -O -no-allocations -parse-as-library -enable-experimental-feature Embedded -enable-experimental-feature Extern'
compiler=${EMBEDDED_SWIFTC:-${SWIFTC:-swiftc}}
# KCore is the port's only Swift package dependency. Compile it as a module
# with its manifest's RawLayout/builtin settings, then compile the port and
# the hard-lockup probe against exactly those module interfaces. The probe
# compile is type evidence for the production shared performance-interrupt
# service path even on hosts whose QEMU or virtual PMU cannot execute it.
# shellcheck disable=SC2086
x64_swiftq_compile "$compiler" -target "$target" $flags \
  -enable-experimental-feature RawLayout -enable-builtin-module \
  -module-name KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" \
  -c "$root/../kcore/Sources/KCore"/*.swift -o "$out/KCore.o"
# shellcheck disable=SC2086
x64_swiftq_compile "$compiler" -target "$target" $flags \
  -module-name TarwinArchX64 -I "$out" \
  -emit-module -emit-module-path "$out/TarwinArchX64.swiftmodule" \
  -c "$root/Sources/TarwinArchX64"/*.swift -o "$out/TarwinArchX64.o"
# shellcheck disable=SC2086
x64_swiftq_compile "$compiler" -target "$target" $flags \
  -module-name HardLockupProbe -I "$out" \
  -c "$root/tests/HardLockupProbe/Probe.swift" -o "$out/HardLockupProbe.o"
echo "x64 freestanding Embedded Swift compilation passed"
