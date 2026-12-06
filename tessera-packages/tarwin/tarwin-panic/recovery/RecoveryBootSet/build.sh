#!/bin/sh
# Build the recovery kernel for one machine into the directory given:
# TarwinPanicRecovery and every kernel module it joins (Embedded Swift, no
# allocation), the recovery composition of `../LiveRecoveryProbe/Probe.swift`,
# `Kernel.swift` and the machine's entry, linked as the static
# position-independent image `recovery-kernel.pie` in the shape
# `tarwin-image-link` converts into a kernel image.
#
#   build.sh <aarch64|x64|rv64> <directory>
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tarwin=$(CDPATH= cd -- "$here/../../.." && pwd)
compiler=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
clang=${CLANG:-}
ld_lld=${LD_LLD:-}
[ -n "$clang" ] || clang=$(command -v clang || true)
[ -n "$ld_lld" ] || ld_lld=$(command -v ld.lld || true)
[ -n "$clang" ] || { echo "build.sh: clang not on PATH (set CLANG)" >&2; exit 2; }
[ -n "$ld_lld" ] || { echo "build.sh: ld.lld not on PATH (set LD_LLD)" >&2; exit 2; }
arch=${1:-}
out=${2:-}

case $arch in
  aarch64) target=aarch64-none-none-elf; asmtarget=aarch64-none-elf; asmflags=; page=16384
    archflags= ;;
  x64)
    # Kernel x64 codegen: ENDBR64 at indirect targets, no switch jump table,
    # no x87/MMX/SSE in compiled code, and no red zone an exception on the
    # same stack could overwrite.
    target=x86_64-unknown-none-elf; asmtarget=x86_64-none-elf; asmflags=; page=4096
    archflags="-Xcc -fcf-protection=branch -Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone -Xllvm -min-jump-table-entries=2147483647 -Xllvm -trap-unreachable" ;;
  rv64)
    # Compiled as `tarboot`'s own rv64 code is: every function begins with a
    # landing pad and no switch becomes a jump table, so the image also runs
    # where a chain has landing pads enforced in supervisor mode.
    target=riscv64-none-none-eabi; asmtarget=riscv64-unknown-elf
    asmflags="-march=rv64gc -mabi=lp64d -mno-relax"; page=16384
    archflags="-Xcc -march=rv64gc_zicfilp1p0 -Xcc -menable-experimental-extensions -Xcc -fcf-protection=branch -Xcc -mabi=lp64d -Xcc -mcmodel=medany -Xcc -mno-relax -Xllvm -max-jump-table-size=0" ;;
  *) echo "usage: build.sh <aarch64|x64|rv64> <directory>" >&2; exit 2 ;;
esac
[ -d "$out" ] || { echo "usage: build.sh <aarch64|x64|rv64> <directory>" >&2; exit 2; }

# The kernel supplies no stack guard.
EMBEDDED_SWIFTFLAGS="$archflags -Xfrontend -disable-stack-protector"
. "$here/../embedded-modules.sh"
dir=$out
compile_recovery_modules

# shellcheck disable=SC2086
"$clang" --target="$asmtarget" $asmflags -c "$here/$arch/Entry.S" -o "$out/Entry.o"
# shellcheck disable=SC2086
nice -n 10 "$compiler" \
    -target "$target" -wmo -Osize -no-allocations -parse-as-library \
    -enable-experimental-feature Embedded \
    -enable-experimental-feature Extern \
    -Xfrontend -function-sections $EMBEDDED_SWIFTFLAGS \
    -I "$out" -module-name RecoveryKernel \
    -c "$here/../LiveRecoveryProbe/Probe.swift" "$here/Kernel.swift" "$here/$arch/Machine.swift" \
    -o "$out/RecoveryKernel.o"

# Every symbol is resolved: nothing the kernel needs is left to something
# that is not there.
# shellcheck disable=SC2086
"$ld_lld" -pie -z norelro -z max-page-size=$page --no-dynamic-linker --gc-sections \
    --defsym PAGE=$page -T "$here/kernel.ld" \
    "$out/Entry.o" "$out/RecoveryKernel.o" $objects -o "$out/recovery-kernel.pie"
