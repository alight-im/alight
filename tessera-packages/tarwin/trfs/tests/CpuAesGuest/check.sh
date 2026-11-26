#!/bin/sh
# The instruction cipher in its freestanding form: compile it
# and TRFS for every kernel target without a heap, then boot the x64,
# aarch64 and rv64 images in QEMU, compare them there with the portable
# cipher, and run a writable encrypted volume on a memory disk under both
# ciphers. A missing QEMU fails the check, and so does one without Zkne and
# Zknd (QEMU before 7.0). QEMU_SYSTEM_X86_64, QEMU_SYSTEM_AARCH64 and
# QEMU_SYSTEM_RISCV64 name other emulator commands.
set -eu
d=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
t=$(CDPATH='' cd -- "$d/../.." && pwd)
root=$(CDPATH='' cd -- "$t/.." && pwd)
c=${SWIFTC:-swiftc}
bin=$(dirname "$(command -v "$c")")
cc=${CC:-$bin/clang}
ld=${LLD:-$bin/ld.lld}
nm=${LLVM_NM:-$bin/llvm-nm}
# TRFS and the kernel packages it is built on, in dependency order.
modules="tarwin-syscall/Sources/TarwinABI tarwin-syscall/Sources/TarwinSyscall
  kcore/Sources/KCore tarwin-object/Sources/TarwinObject tarwin-mm/Sources/TarwinMM
  tarwin-ipc/Sources/TarwinIPC tarwin-device/Sources/TarwinIoCompletion
  trfs/Sources/TarwinFsWire trfs/Sources/TRFS"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
build() {
  target=$1 triple=$2
  shift 2
  o="$out/$target"
  mkdir -p "$o"
  flags="-enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-experimental-feature Volatile \
    -enable-builtin-module -Xfrontend -function-sections -O -wmo -target $target \
    -parse-as-library -no-allocations -I $o"
  for path in $modules; do
    name=${path##*/}
    # shellcheck disable=SC2086
    "$c" $flags -emit-module -emit-module-path "$o/$name.swiftmodule" -module-name "$name" \
      -c -o "$o/$name.o" "$root/$path"/*.swift
  done
  # shellcheck disable=SC2086
  "$c" $flags -module-name CpuAesGuest -emit-object -o "$o/guest.o" \
    "$t/Sources/TRFSCpuAes/CpuAesXtsCipher.swift" "$d/Guest.swift" "$d/Volume.swift"
  for s in X64 Aarch64 Rv64; do
    "$cc" --target="$triple" "$@" -c "$t/Sources/TRFSAesAsm/$s.S" -o "$o/$s.o"
  done
  if "$nm" -u "$o/guest.o" "$o/TRFS.o" | grep -Eq 'swift_(retain|release|allocObject)'; then
    echo "$target: unexpected runtime dependency" >&2
    exit 1
  fi
  echo "$target: instruction cipher and encrypted volume compiled without allocations"
}
image() {
  target=$1 triple=$2 boot=$3 base=$4
  shift 4
  o="$out/$target"
  "$cc" --target="$triple" "$@" -c "$d/$boot" -o "$o/boot.o"
  if [ "$boot" = X64Boot.S ]; then
    cp "$d/X64.ld" "$o/image.ld"
  else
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
  fi
  objects=
  for path in $modules; do objects="$objects $o/${path##*/}.o"; done
  # Only what the guest reaches is linked: the kernel packages TRFS is built
  # on name symbols of a whole kernel.
  # shellcheck disable=SC2086
  "$ld" --gc-sections -T "$o/image.ld" -o "$o/guest.elf" "$o/boot.o" "$o/guest.o" \
    $objects "$o/X64.o" "$o/Aarch64.o" "$o/Rv64.o"
}
run() {
  target=$1
  shift
  command -v "$1" >/dev/null || { echo "$target: $1 is not installed" >&2; exit 1; }
  timeout "${CPU_AES_GUEST_TIMEOUT:-120}" "$@" -display none -monitor none -serial stdio \
    -kernel "$out/$target/guest.elf" >"$out/$target/console" 2>&1 || true
  if ! grep -q 'CPUAES PASS' "$out/$target/console"; then
    echo "$target: the instruction cipher or the encrypted volume failed" >&2
    cat "$out/$target/console" >&2
    exit 1
  fi
  echo "$target: instruction cipher agrees with the portable cipher, and each mounts the volume the other wrote"
}
build x86_64-unknown-none-elf x86_64-unknown-none-elf
build aarch64-none-none-elf aarch64-none-elf
build riscv64-none-none-eabi riscv64-unknown-none-elf -march=rv64gc -mabi=lp64
image x86_64-unknown-none-elf x86_64-unknown-none-elf X64Boot.S 0x200000
image aarch64-none-none-elf aarch64-none-elf Aarch64Boot.S 0x40080000
image riscv64-none-none-eabi riscv64-unknown-none-elf Rv64Boot.S 0x80000000 -march=rv64gc -mabi=lp64
run x86_64-unknown-none-elf "${QEMU_SYSTEM_X86_64:-qemu-system-x86_64}" -M microvm -cpu max -m 128 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04
run aarch64-none-none-elf "${QEMU_SYSTEM_AARCH64:-qemu-system-aarch64}" -M virt -cpu max -m 128
run riscv64-none-none-eabi "${QEMU_SYSTEM_RISCV64:-qemu-system-riscv64}" -M virt -cpu rv64,zkne=on,zknd=on -bios none -m 128
