#!/bin/sh
# Build tarboot as a raw payload for a SoC boot chain.
#
#   build.sh <aarch64|rv64> <output directory>
#
# Produces `tarboot.elf` (symbols) and `tarboot.img`, the flat image a chain
# loads and enters at its first byte (decision BO-055). Tools come from PATH;
# EMBEDDED_SWIFTC names another Embedded Swift compiler.
set -eu
arch=${1:?usage: build.sh <aarch64|rv64> <output directory>}
out=${2:?usage: build.sh <aarch64|rv64> <output directory>}
here=$(cd "$(dirname "$0")" && pwd)
tarwin=$(cd "$here/../.." && pwd)
. "$here/../swiftq.sh"
case $arch in
  aarch64) triple=aarch64-none-none-elf asmtriple=aarch64-none-none-elf; machine="-Xcc -mstrict-align"; assemble= ;;
  rv64)
    # The image runs anywhere in memory: every address is PC-relative. It
    # also runs where the chain enforces landing pads in supervisor mode
    # (decision BO-079): every function begins with one, and a switch does
    # not become a jump table, whose dispatch would be an indirect jump to
    # code that has none.
    triple=riscv64-none-none-eabi asmtriple=riscv64-unknown-elf
    machine="-Xcc -mstrict-align -Xcc -march=rv64gc_zicfilp1p0 -Xcc -menable-experimental-extensions -Xcc -fcf-protection=branch -Xcc -mabi=lp64d -Xcc -mcmodel=medany -Xcc -mno-relax -Xllvm -max-jump-table-size=0"
    assemble="-march=rv64gc -mabi=lp64d -mno-relax" ;;
  *) echo "build.sh: no raw payload for $arch" >&2; exit 2 ;;
esac
swiftc=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
for tool in clang ld.lld llvm-objcopy llvm-objdump; do
  command -v "$tool" >/dev/null || { echo "build.sh: $tool not on PATH" >&2; exit 2; }
done
mkdir -p "$out"
# The payload runs with the MMU off, where memory is device memory and an
# unaligned access faults: nothing may be compiled to rely on one.
flags="$machine -target $triple -enable-experimental-feature Embedded -enable-experimental-feature RawLayout
  -enable-builtin-module -wmo -O -Xfrontend -disable-stack-protector -parse-as-library -I $out"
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
# shellcheck disable=SC2086
tarboot_swiftq nice -n 10 "$swiftc" $flags -no-allocations -module-name TarbootPayload -c \
  -o "$out/payload.o" "$here/Runtime.swift" "$here/Console.swift" "$here/RootOfTrust.swift" "$here/Boot.swift" "$here/$arch/Main.swift"
# shellcheck disable=SC2086
tarboot_swiftq clang -target "$asmtriple" $assemble -c "$here/$arch/Entry.S" -o "$out/entry.o"
tarboot_swiftq ld.lld -pie -z norelro -z max-page-size=4096 --no-dynamic-linker -T "$here/$arch/payload.ld" \
  -o "$out/tarboot.elf" "$out/entry.o" "$out/payload.o"
llvm-objcopy -O binary "$out/tarboot.elf" "$out/tarboot.img"
[ "$arch" != rv64 ] || sh "$here/rv64/landing-pads.sh" "$out/tarboot.elf" "$out/tarboot.img"
