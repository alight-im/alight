#!/bin/sh
# Compile the x64 port in the kernel's freestanding no-allocation Embedded
# Swift mode. Hosted tests exercise serializers but cannot expose accidental
# runtime-array storage behind architecture conditionals.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/compile-queue.sh"
root=$(CDPATH= cd -- "$here/.." && pwd)
out=${TMPDIR:-/tmp}/tarwin-x64-embedded.$$
trap 'rm -rf "$out"' EXIT HUP INT TERM
mkdir "$out"
target=x86_64-unknown-none-elf
flags='-wmo -O -no-allocations -parse-as-library -enable-experimental-feature Embedded -enable-experimental-feature Extern'
# KCore is the port's only Swift package dependency. Compile it as a module
# with its manifest's RawLayout/builtin settings, then compile the port itself.
# shellcheck disable=SC2086
x64_swiftq_compile swiftc -target "$target" $flags \
  -enable-experimental-feature RawLayout -enable-builtin-module \
  -module-name KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" \
  -c "$root/../kcore/Sources/KCore"/*.swift -o "$out/KCore.o"
# shellcheck disable=SC2086
x64_swiftq_compile swiftc -target "$target" $flags \
  -module-name TarwinArchX64 -I "$out" \
  -emit-module -emit-module-path "$out/TarwinArchX64.swiftmodule" \
  -c "$root/Sources/TarwinArchX64"/*.swift -o "$out/TarwinArchX64.o"
echo "x64 freestanding Embedded Swift compilation passed"
