#!/bin/sh
# Build tarboot as a PE32+ UEFI application (Tarwin.md section 6.2).
#
#   build.sh <aarch64|x64|rv64> <output directory>
#
# Produces `<output directory>/tarboot.efi`. The image carries the trust
# material it enforces (decision BO-057); name each file in the environment:
#
#   TARBOOT_RELEASE_ROOT   DER certificate of the Tessera release root
#   TARBOOT_PLATFORM_ROOT  DER certificate of the user-enrolled platform root
#   TARBOOT_REVOCATIONS    the train's revocation list
#
# At least one root and the revocation list are required: an image without
# them could boot nothing. Tools come from PATH; EMBEDDED_SWIFTC names
# another Embedded Swift compiler.
set -eu
usage='usage: build.sh <aarch64|x64|rv64> <output directory>'
arch=${1:?$usage}
out=${2:?$usage}
here=$(cd "$(dirname "$0")" && pwd)
tarwin=$(cd "$here/../.." && pwd)
. "$here/../swiftq.sh"
case $arch in
  aarch64) triple=aarch64-none-none-elf; pe=aarch64-unknown-windows-msvc; defines=; align=-mstrict-align ;;
  x64) triple=x86_64-unknown-none-elf; pe=x86_64-unknown-windows-msvc; defines="-D TARBOOT_EFI_PE_COFF"; align= ;;
  # No toolchain emits PE32+ for RISC-V: the application is linked as a
  # position-independent ELF and copied out flat behind the PE32+ header
  # rv64/Entry.S writes (decision BO-071).
  # Like the raw payload it carries landing pads, for firmware that runs
  # with them enforced, and no jump tables (decision BO-079).
  rv64) triple=riscv64-none-none-eabi; pe=; defines=; align=-mstrict-align
    machine="-Xcc -march=rv64gc_zicfilp1p0 -Xcc -menable-experimental-extensions -Xcc -fcf-protection=branch -Xcc -mabi=lp64d -Xcc -mcmodel=medany -Xcc -mno-relax -Xllvm -max-jump-table-size=0" ;;
  *) echo "build.sh: no UEFI application for $arch" >&2; exit 2 ;;
esac
swiftc=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
if [ -n "$pe" ]; then tools="clang lld-link"; else tools="clang ld.lld llvm-objcopy llvm-objdump"; fi
for tool in $tools; do
  command -v "$tool" >/dev/null || { echo "build.sh: $tool not on PATH" >&2; exit 2; }
done
[ -n "${TARBOOT_RELEASE_ROOT:-}${TARBOOT_PLATFORM_ROOT:-}" ] || {
  echo "build.sh: set TARBOOT_RELEASE_ROOT or TARBOOT_PLATFORM_ROOT" >&2; exit 2; }
[ -s "${TARBOOT_REVOCATIONS:-}" ] || {
  echo "build.sh: set TARBOOT_REVOCATIONS to the train's revocation list" >&2; exit 2; }
mkdir -p "$out/trust"
blob() { # variable value, name inside the image
  if [ -n "$1" ]; then
    [ -s "$1" ] || { echo "build.sh: $1 is missing or empty" >&2; exit 2; }
    cp "$1" "$out/trust/$2"
  else
    : > "$out/trust/$2"
  fi
}
blob "${TARBOOT_RELEASE_ROOT:-}" release-root.der
blob "${TARBOOT_PLATFORM_ROOT:-}" platform-root.der
blob "$TARBOOT_REVOCATIONS" revocations.bin

# After ExitBootServices the aarch64 application leaves firmware's
# translation and runs with the MMU off, where memory is device memory and
# an unaligned access faults: nothing there may be compiled to rely on one.
# rv64 harts need not support unaligned accesses at all. x64 keeps paging on
# (section 6.6) and has no such rule.
flags="${align:+-Xcc $align} ${machine:-} -target $triple -enable-experimental-feature Embedded -enable-experimental-feature RawLayout
  -enable-experimental-feature Extern -enable-builtin-module -wmo -O
  -Xfrontend -disable-stack-protector -parse-as-library -I $out $defines"
module() { # name, extra flags, sources...
  name=$1 extra=$2
  shift 2
  # shellcheck disable=SC2086
  tarboot_swiftq nice -n 10 "$swiftc" $flags $extra -module-name "$name" -emit-module \
    -emit-module-path "$out/$name.swiftmodule" "$@"
}
module KCore -no-allocations "$tarwin"/kcore/Sources/KCore/*.swift
module TarwinBoot -no-allocations "$tarwin"/tarwin-boot/Sources/TarwinBoot/*.swift
module TarwinSecurity "" "$tarwin"/tarwin-security/Sources/TarwinSecurity/*.swift
module Tarboot -no-allocations "$here"/../Sources/Tarboot/*.swift \
  "$here"/../Sources/Tarboot/BootLoader/*.swift "$here"/../Sources/Tarboot/Signing/*.swift
if [ -z "$pe" ]; then
  # One object for the application and the memory routines, the latter in
  # their own module so no pass rewrites one into a call to itself.
  # shellcheck disable=SC2086
  tarboot_swiftq nice -n 10 "$swiftc" $flags -no-allocations -module-name TarbootApplication -c \
    -o "$out/application.o" "$here/Support.swift" "$here/$arch"/*.swift
  # shellcheck disable=SC2086
  tarboot_swiftq nice -n 10 "$swiftc" $flags -no-allocations -module-name TarbootRuntime -c \
    -o "$out/runtime.o" "$here/../soc/Runtime.swift"
  tarboot_swiftq clang -target riscv64-unknown-elf -march=rv64gc -mabi=lp64d -mno-relax -Wa,-I"$out/trust" \
    -c "$here/$arch/Entry.S" -o "$out/entry.o"
  tarboot_swiftq ld.lld -pie -z norelro -z max-page-size=4096 --no-dynamic-linker --gc-sections \
    -T "$here/$arch/application.ld" -o "$out/tarboot.elf" \
    "$out/entry.o" "$out/application.o" "$out/runtime.o"
  llvm-objcopy -O binary "$out/tarboot.elf" "$out/tarboot.efi"
  sh "$here/../soc/rv64/landing-pads.sh" "$out/tarboot.elf" "$out/tarboot.efi"
  exit 0
fi
# Embedded Swift modules carry their bodies: the application's one LLVM
# module holds everything the image needs. The memory routines are their own
# object, outside link-time optimization, so no pass rewrites one into a call
# to itself.
# shellcheck disable=SC2086
tarboot_swiftq nice -n 10 "$swiftc" $flags -no-allocations -module-name TarbootApplication -emit-ir \
  -o "$out/application.ll" "$here/Support.swift" "$here/$arch"/*.swift
# shellcheck disable=SC2086
tarboot_swiftq nice -n 10 "$swiftc" $flags -no-allocations -module-name TarbootRuntime -emit-ir \
  -o "$out/runtime.ll" "$here/../soc/Runtime.swift"
tarboot_swiftq nice -n 10 clang -target "$pe" $align -mno-stack-arg-probe -flto -O2 -Wno-override-module \
  -c "$out/application.ll" -o "$out/application.obj"
tarboot_swiftq clang -target "$pe" $align -mno-stack-arg-probe -O0 -Wno-override-module \
  -c "$out/runtime.ll" -o "$out/runtime.obj"
tarboot_swiftq clang -target "$pe" -Wa,-I"$out/trust" -c "$here/$arch/Entry.S" -o "$out/entry.obj"
tarboot_swiftq lld-link /subsystem:efi_application /entry:efi_main /nodefaultlib /opt:ref \
  "/out:$out/tarboot.efi" "$out/application.obj" "$out/runtime.obj" "$out/entry.obj"
