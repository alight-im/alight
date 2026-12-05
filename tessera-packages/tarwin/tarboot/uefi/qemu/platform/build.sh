#!/bin/sh
# Build the QEMU platform stand-in (Main.swift) as a PE32+ UEFI application.
#
#   build.sh <aarch64|x64|rv64> <output directory>
#
# Produces `<output directory>/platform.efi`. Tools come from PATH;
# EMBEDDED_SWIFTC names another Embedded Swift compiler.
set -eu
usage='usage: build.sh <aarch64|x64|rv64> <output directory>'
arch=${1:?$usage}
out=${2:?$usage}
here=$(cd "$(dirname "$0")" && pwd)
. "$here/../../../swiftq.sh"
case $arch in
  aarch64) triple=aarch64-none-none-elf; pe=aarch64-unknown-windows-msvc ;;
  x64) triple=x86_64-unknown-none-elf; pe=x86_64-unknown-windows-msvc ;;
  # As tarboot's rv64 application, no toolchain emits PE32+ for RISC-V:
  # link a position-independent ELF and copy it out flat behind the PE32+
  # header rv64/Entry.S writes.
  rv64) triple=riscv64-none-none-eabi; pe= ;;
  *) echo "build.sh: no platform stand-in for $arch" >&2; exit 2 ;;
esac
swiftc=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
mkdir -p "$out"
flags="-target $triple -enable-experimental-feature Embedded -enable-builtin-module -wmo -O
  -Xfrontend -disable-stack-protector -parse-as-library -no-allocations"
if [ -z "$pe" ]; then
  machine="-Xcc -mstrict-align -Xcc -march=rv64gc_zicfilp1p0 -Xcc -menable-experimental-extensions -Xcc -fcf-protection=branch -Xcc -mabi=lp64d -Xcc -mcmodel=medany -Xcc -mno-relax -Xllvm -max-jump-table-size=0"
  # shellcheck disable=SC2086
  tarboot_swiftq nice -n 10 "$swiftc" $flags $machine -module-name PlatformStandIn -c \
    -o "$out/platform.o" "$here/Main.swift" "$here/DeviceTree.swift"
  # shellcheck disable=SC2086
  tarboot_swiftq nice -n 10 "$swiftc" $flags $machine -module-name PlatformRuntime -c \
    -o "$out/platform-runtime.o" "$here/../../../soc/Runtime.swift"
  tarboot_swiftq clang -target riscv64-unknown-elf -march=rv64gc -mabi=lp64d -mno-relax \
    -c "$here/rv64/Entry.S" -o "$out/entry.o"
  tarboot_swiftq ld.lld -pie -z norelro -z max-page-size=4096 --no-dynamic-linker --gc-sections \
    -T "$here/rv64/application.ld" -o "$out/platform.elf" \
    "$out/entry.o" "$out/platform.o" "$out/platform-runtime.o"
  llvm-objcopy -O binary "$out/platform.elf" "$out/platform.efi"
  sh "$here/../../../soc/rv64/landing-pads.sh" "$out/platform.elf" "$out/platform.efi"
  exit 0
fi
# shellcheck disable=SC2086
tarboot_swiftq nice -n 10 "$swiftc" $flags -module-name PlatformStandIn -emit-ir -o "$out/platform.ll" \
  "$here/Main.swift" "$here/DeviceTree.swift"
# shellcheck disable=SC2086
tarboot_swiftq nice -n 10 "$swiftc" $flags -module-name PlatformRuntime -emit-ir -o "$out/platform-runtime.ll" \
  "$here/../../../soc/Runtime.swift"
tarboot_swiftq clang -target "$pe" -mno-stack-arg-probe -flto -O2 -Wno-override-module \
  -c "$out/platform.ll" -o "$out/platform.obj"
tarboot_swiftq clang -target "$pe" -mno-stack-arg-probe -O0 -Wno-override-module \
  -c "$out/platform-runtime.ll" -o "$out/platform-runtime.obj"
tarboot_swiftq lld-link /subsystem:efi_application /entry:efi_main /nodefaultlib /opt:ref \
  "/out:$out/platform.efi" "$out/platform.obj" "$out/platform-runtime.obj"
