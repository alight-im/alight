#!/bin/sh
# Compile the rv64 port in the kernel's freestanding no-allocation Embedded
# Swift mode. Hosted tests exercise serializers but cannot expose accidental
# runtime-array storage behind architecture conditionals. The platform
# harness's TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC wins; otherwise EMBEDDED_SWIFTC
# (or SWIFTC) names the swift.org compiler whose freestanding Embedded
# library Xcode does not carry.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
out=${TMPDIR:-/tmp}/tarwin-rv64-embedded.$$
trap 'rm -rf "$out"' EXIT HUP INT TERM
mkdir "$out"
target=riscv64-none-none-eabi
flags='-wmo -O -no-allocations -parse-as-library -enable-experimental-feature Embedded -enable-experimental-feature Extern'
compiler=${TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC:-${EMBEDDED_SWIFTC:-${SWIFTC:-swiftc}}}

compile_swiftc() {
  if [ "${TARWIN_SCRIPT_QUEUE:-}" = yes ] || [ -n "${SWIFTQ_HELD:-}" ]; then
    "$compiler" "$@"
  elif [ -n "${TARWIN_SWIFTQ:-}" ]; then
    "$TARWIN_SWIFTQ" run "$compiler" "$@"
  elif command -v swiftq >/dev/null 2>&1; then
    swiftq run "$compiler" "$@"
  else
    echo "swiftq is required for rv64 Embedded Swift compilation" >&2
    exit 1
  fi
}

# KCore is the port's only Swift package dependency. Compile it as a module
# with its manifest's RawLayout/builtin settings, then compile the port and
# the hard-lockup probe against exactly those module interfaces. The probe
# compile is type evidence for the production counter overflow service path
# even on hosts whose QEMU or firmware cannot execute it.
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
# shellcheck disable=SC2086
compile_swiftc -target "$target" $flags \
  -module-name HardLockupProbe -I "$out" \
  -c "$root/tests/HardLockupProbe/Probe.swift" -o "$out/HardLockupProbe.o"
echo "rv64 freestanding Embedded Swift compilation passed"
