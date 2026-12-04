#!/bin/sh
# Build the QEMU platform stand-in (Main.swift) as a PE32+ UEFI application.
#
#   build.sh <aarch64|x64> <output directory>
#
# Produces `<output directory>/platform.efi`. Tools come from PATH;
# EMBEDDED_SWIFTC names another Embedded Swift compiler.
set -eu
usage='usage: build.sh <aarch64|x64> <output directory>'
arch=${1:?$usage}
out=${2:?$usage}
here=$(cd "$(dirname "$0")" && pwd)
case $arch in
  aarch64) triple=aarch64-none-none-elf; pe=aarch64-unknown-windows-msvc ;;
  x64) triple=x86_64-unknown-none-elf; pe=x86_64-unknown-windows-msvc ;;
  *) echo "build.sh: no platform stand-in for $arch" >&2; exit 2 ;;
esac
swiftc=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
mkdir -p "$out"
flags="-target $triple -enable-experimental-feature Embedded -enable-builtin-module -wmo -O
  -Xfrontend -disable-stack-protector -parse-as-library -no-allocations"
# shellcheck disable=SC2086
nice -n 10 "$swiftc" $flags -module-name PlatformStandIn -emit-ir -o "$out/platform.ll" \
  "$here/Main.swift"
# shellcheck disable=SC2086
nice -n 10 "$swiftc" $flags -module-name PlatformRuntime -emit-ir -o "$out/platform-runtime.ll" \
  "$here/../../../soc/Runtime.swift"
clang -target "$pe" -mno-stack-arg-probe -flto -O2 -Wno-override-module \
  -c "$out/platform.ll" -o "$out/platform.obj"
clang -target "$pe" -mno-stack-arg-probe -O0 -Wno-override-module \
  -c "$out/platform-runtime.ll" -o "$out/platform-runtime.obj"
lld-link /subsystem:efi_application /entry:efi_main /nodefaultlib /opt:ref \
  "/out:$out/platform.efi" "$out/platform.obj" "$out/platform-runtime.obj"
