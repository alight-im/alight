#!/bin/sh
# The instruction cipher on the processors the host cannot run: compile it
# for every kernel target without a heap, then boot the aarch64 and rv64
# images in QEMU and compare it there with the portable cipher. x64 runs in
# the package's host tests. A missing QEMU fails the check, and so does one
# without Zkne and Zknd (QEMU before 7.0). QEMU_SYSTEM_AARCH64 and
# QEMU_SYSTEM_RISCV64 name other emulator commands.
set -eu
d=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
t=$(CDPATH='' cd -- "$d/../.." && pwd)
c=${SWIFTC:-swiftc}
bin=$(dirname "$(command -v "$c")")
cc=${CC:-$bin/clang}
ld=${LLD:-$bin/ld.lld}
nm=${LLVM_NM:-$bin/llvm-nm}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
build() {
  target=$1 triple=$2
  shift 2
  o="$out/$target"
  mkdir -p "$o"
  flags="-enable-experimental-feature Embedded -enable-experimental-feature Extern -O -wmo \
    -target $target -parse-as-library -no-allocations -I $o"
  # shellcheck disable=SC2086
  "$c" $flags -emit-module -emit-module-path "$o/TRFS.swiftmodule" -module-name TRFS \
    -emit-object -o "$o/trfs.o" "$t/Sources/TRFS/Pager.swift" \
    "$t/Sources/TRFS/XtsSector.swift" "$t/Sources/TRFS/Aes256Xts.swift"
  # shellcheck disable=SC2086
  "$c" $flags -module-name CpuAesGuest -emit-object -o "$o/guest.o" \
    "$t/Sources/TRFSCpuAes/CpuAesXtsCipher.swift" "$d/Guest.swift"
  for s in X64 Aarch64 Rv64; do
    "$cc" --target="$triple" "$@" -c "$t/Sources/TRFSAesAsm/$s.S" -o "$o/$s.o"
  done
  if "$nm" -u "$o/guest.o" "$o/trfs.o" | grep -Eq 'swift_(retain|release|allocObject)'; then
    echo "$target: unexpected runtime dependency" >&2
    exit 1
  fi
  echo "$target: instruction cipher compiled without allocations"
}
image() {
  target=$1 triple=$2 boot=$3 base=$4
  shift 4
  o="$out/$target"
  "$cc" --target="$triple" "$@" -c "$d/$boot" -o "$o/boot.o"
  cat >"$o/image.ld" <<LD
ENTRY(_start)
SECTIONS {
  . = $base;
  .text : { *(.text.boot) *(.text*) }
  .rodata : { *(.rodata*) *(.srodata*) }
  .data : { *(.data*) *(.sdata*) }
  .bss : { *(.bss*) *(.sbss*) *(COMMON) }
}
LD
  "$ld" -T "$o/image.ld" -o "$o/guest.elf" "$o/boot.o" "$o/guest.o" "$o/trfs.o" \
    "$o/X64.o" "$o/Aarch64.o" "$o/Rv64.o"
}
run() {
  target=$1
  shift
  command -v "$1" >/dev/null || { echo "$target: $1 is not installed" >&2; exit 1; }
  timeout "${CPU_AES_GUEST_TIMEOUT:-120}" "$@" -display none -monitor none -serial stdio \
    -kernel "$out/$target/guest.elf" >"$out/$target/console" 2>&1 || true
  if ! grep -q 'CPUAES PASS' "$out/$target/console"; then
    echo "$target: instruction cipher differs from the portable cipher" >&2
    cat "$out/$target/console" >&2
    exit 1
  fi
  echo "$target: instruction cipher agrees with the portable cipher on the processor"
}
build x86_64-unknown-none-elf x86_64-unknown-none-elf
build aarch64-none-none-elf aarch64-none-elf
build riscv64-none-none-eabi riscv64-unknown-none-elf -march=rv64gc -mabi=lp64
image aarch64-none-none-elf aarch64-none-elf Aarch64Boot.S 0x40080000
image riscv64-none-none-eabi riscv64-unknown-none-elf Rv64Boot.S 0x80000000 -march=rv64gc -mabi=lp64
run aarch64-none-none-elf "${QEMU_SYSTEM_AARCH64:-qemu-system-aarch64}" -M virt -cpu max -m 128
run riscv64-none-none-eabi "${QEMU_SYSTEM_RISCV64:-qemu-system-riscv64}" -M virt -cpu rv64,zkne=on,zknd=on -bios none -m 128
