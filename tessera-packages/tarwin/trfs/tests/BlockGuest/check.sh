#!/bin/sh
# A writable encrypted TRFS volume on a block device, in a guest: the kernel
# keyring and volume-key derivation, sector encryption, block channel,
# scheduler and A.4 rings, and behind the rings a virtio-blk driver that is
# handed ring records and DMA grants and nothing else. It is compiled for
# every kernel target without a heap, then booted on x64, aarch64 and rv64 in
# QEMU over a disk file. Three boots share one disk (format and fill, mount
# and write more, mount and check), with the device discarding the unused
# volume and each boot's swap extent. The disk is searched for plaintext
# after each. A fourth boot, on a volume stored in
# the clear, is the control: there the search has to find it. The fifth pair
# of boots is the power-loss check on a fresh disk: the writer formats an
# encrypted volume, announces ready, and writes one numbered page per
# transaction, acknowledging each on the serial line only once its anchor is
# durable; the script kills the virtual machine with SIGKILL after a random
# delay, boots the verifier on the same disk and requires the recovered
# stream to be a whole, intact prefix covering every acknowledged write.
# Writes QEMU never issued are lost exactly as a device's unflushed writes
# are; writes it had issued survive in the host's pages, so a lost
# acknowledged write is a defect in the volume's ordering, not in the model.
# A missing QEMU fails the check. QEMU_SYSTEM_X86_64, QEMU_SYSTEM_AARCH64 and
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
# TRFS, its block path and the kernel packages they are built on, in
# dependency order.
modules="tarwin-syscall/Sources/TarwinABI tarwin-syscall/Sources/TarwinSyscall
  kcore/Sources/KCore tarwin-object/Sources/TarwinObject tarwin-mm/Sources/TarwinMM
  tarwin-ipc/Sources/TarwinIPC tarwin-device/Sources/TarwinIoCompletion
  tarwin-security/Sources/TarwinSecurity
  tarwin-block/Sources/TarwinBlockWire tarwin-block/Sources/TarwinBlock
  tarwin-block/qos/Sources/TarwinBlockQos
  trfs/Sources/TarwinFsWire trfs/Sources/TRFS trfs/Sources/TRFSCpuAes
  trfs/Sources/TRFSKeys trfs/Sources/TRFSBlock"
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
  "$c" $flags -module-name BlockGuest -emit-object -o "$o/guest.o" \
    "$d/Driver.swift" "$d/Guest.swift"
  for s in X64 Aarch64 Rv64; do
    "$cc" --target="$triple" "$@" -c "$t/Sources/TRFSAesAsm/$s.S" -o "$o/$s.o"
  done
  if "$nm" -u "$o/guest.o" "$o/TRFS.o" "$o/TRFSBlock.o" |
    grep -Eq 'swift_(retain|release|allocObject)'; then
    echo "$target: unexpected runtime dependency" >&2
    exit 1
  fi
  echo "$target: volume, block path and driver compiled without allocations"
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
# The number of disk sectors that hold the plaintext of a file or of a swap
# frame. Both are a 16-byte text repeated, so one repetition is enough.
plaintext() {
  LC_ALL=C grep -a -c -e 'TARWIN-PLAINTXT!' -e 'SWAPPED-PLAINTXT' -e 'plain-' "$1" || true
}
boot() {
  target=$1 disk=$2 stage=$3
  shift 3
  # The stage is the first byte of the disk, before the partition.
  # shellcheck disable=SC2059
  printf "\\00$stage" | dd of="$disk" bs=1 count=1 conv=notrunc 2>/dev/null
  timeout "${BLOCK_GUEST_TIMEOUT:-300}" "$@" -display none -monitor none -serial stdio \
    -global virtio-mmio.force-legacy=false \
    -drive "file=$disk,if=none,format=raw,id=disk,discard=unmap" \
    -device virtio-blk-device,drive=disk,discard_granularity=4096 \
    -kernel "$out/$target/guest.elf" \
    >"$out/$target/console" 2>&1 || true
  if ! grep -q "BLOCKGUEST PASS $stage 00" "$out/$target/console"; then
    echo "$target: stage $stage failed" >&2
    cat "$out/$target/console" >&2
    exit 1
  fi
}
# Power loss of a live machine: the writer boots on a fresh disk, the script
# kills it with SIGKILL inside a random window after it announces ready, and
# the verifier boots on the same disk. The serial log's acknowledgements are
# the durability contract: each one names a write whose anchor was durable
# before the machine died.
powercut() {
  target=$1
  shift
  disk="$out/$target/crash.img"
  console5="$out/$target/console5"
  dd if=/dev/zero of="$disk" bs=1048576 count=32 2>/dev/null
  printf "\\005" | dd of="$disk" bs=1 count=1 conv=notrunc 2>/dev/null
  # No timeout wrapper: the script owns this machine's lifetime exactly, and
  # SIGKILL must reach the emulator, not a supervising process.
  "$@" -display none -monitor none -serial stdio \
    -global virtio-mmio.force-legacy=false \
    -drive "file=$disk,if=none,format=raw,id=disk,discard=unmap" \
    -device virtio-blk-device,drive=disk,discard_granularity=4096 \
    -kernel "$out/$target/guest.elf" \
    >"$console5" 2>&1 &
  pid=$!
  waited=0
  while ! grep -q "BLOCKGUEST READY" "$console5" 2>/dev/null; do
    waited=$((waited + 1))
    if [ "$waited" -gt 600 ] || ! kill -0 "$pid" 2>/dev/null; then
      echo "$target: the power-loss writer never became ready" >&2
      cat "$console5" >&2
      kill -9 "$pid" 2>/dev/null || true
      exit 1
    fi
    sleep 0.1
  done
  ms=$((1200 + RANDOM % 1500))
  sleep "$(printf '%d.%03d' $((ms / 1000)) $((ms % 1000)))"
  kill -9 "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  boot "$target" "$disk" 6 "$@"
  acked=$(grep -c '^ACK ' "$console5" || true)
  stream=$(sed -n 's/^STREAM \([0-9a-f]\{16\}\).*/\1/p' "$out/$target/console" | head -n 1)
  if [ -z "$stream" ]; then
    echo "$target: the power-loss verifier reported no stream" >&2
    cat "$out/$target/console" >&2
    exit 1
  fi
  present=$((16#$stream))
  if [ "$acked" -lt 1 ]; then
    echo "$target: the writer acknowledged nothing before the kill" >&2
    cat "$console5" >&2
    exit 1
  fi
  if [ "$present" -lt "$acked" ]; then
    echo "$target: power loss lost durable writes: $acked acknowledged, $present present" >&2
    exit 1
  fi
  echo "$target: power loss after $ms ms: $acked writes acknowledged mid-stream, $present pages recovered whole"
}

run() {
  target=$1
  shift
  command -v "$1" >/dev/null || { echo "$target: $1 is not installed" >&2; exit 1; }
  sealed="$out/$target/sealed.img" clear="$out/$target/clear.img"
  dd if=/dev/zero of="$sealed" bs=1048576 count=8 2>/dev/null
  dd if=/dev/zero of="$clear" bs=1048576 count=8 2>/dev/null
  for stage in 1 2 3; do
    boot "$target" "$sealed" "$stage" "$@"
    found=$(plaintext "$sealed")
    if [ "$found" != 0 ]; then
      echo "$target: plaintext reached the disk in stage $stage" >&2
      exit 1
    fi
  done
  # More than the two anchors was written, so the search above read a volume.
  used=$(LC_ALL=C tr -d '\000' <"$sealed" | wc -c)
  if [ "$used" -lt 65536 ]; then
    echo "$target: the encrypted disk is nearly empty" >&2
    exit 1
  fi
  boot "$target" "$clear" 4 "$@"
  if [ "$(plaintext "$clear")" = 0 ]; then
    echo "$target: the control volume left no plaintext, so the search proves nothing" >&2
    exit 1
  fi
  powercut "$target" "$@"
  echo "$target: three boots mounted, discarded, wrote and swapped on an encrypted volume through the block driver; the disk holds no plaintext"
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
run riscv64-none-none-eabi "${QEMU_SYSTEM_RISCV64:-qemu-system-riscv64}" -M virt -bios none -m 128
