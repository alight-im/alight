#!/bin/sh
# Compile the rv64 port in the kernel's freestanding no-allocation Embedded
# Swift mode. Hosted tests exercise serializers but cannot expose accidental
# runtime-array storage behind architecture conditionals.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
out=${TMPDIR:-/tmp}/tarwin-rv64-embedded.$$
trap 'rm -rf "$out"' EXIT HUP INT TERM
mkdir "$out"
target=riscv64-none-none-eabi
flags='-wmo -O -no-allocations -parse-as-library -enable-experimental-feature Embedded -enable-experimental-feature Extern'

compile_swiftc() {
  if [ "${TARWIN_SCRIPT_QUEUE:-}" = yes ] || [ -n "${SWIFTQ_HELD:-}" ]; then
    swiftc "$@"
  elif [ -n "${TARWIN_SWIFTQ:-}" ]; then
    "$TARWIN_SWIFTQ" run swiftc "$@"
  elif command -v swiftq >/dev/null 2>&1; then
    swiftq run swiftc "$@"
  else
    echo "swiftq is required for rv64 Embedded Swift compilation" >&2
    exit 1
  fi
}

# KCore is the port's only Swift package dependency. Compile it as a module
# with its manifest's RawLayout/builtin settings, then compile the port itself.
# shellcheck disable=SC2086
compile_swiftc -target "$target" $flags \
  -enable-experimental-feature RawLayout -enable-builtin-module \
  -module-name KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" \
  -c "$root/../kcore/Sources/KCore"/*.swift -o "$out/KCore.o"
# shellcheck disable=SC2086
compile_swiftc -target "$target" $flags \
  -module-name TarwinArchRv64 -I "$out" \
  -emit-module -emit-module-path "$out/TarwinArchRv64.swiftmodule" \
  -c "$root/Sources/TarwinArchRv64"/*.swift -o "$out/TarwinArchRv64.o"
echo "rv64 freestanding Embedded Swift compilation passed"
