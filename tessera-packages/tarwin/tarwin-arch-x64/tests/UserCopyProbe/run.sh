#!/bin/sh
# Execute the real x64 user-copy objects in QEMU. The probe covers the
# positive copy shapes, genuine user-permission accesses under SMAP, and exact
# kernel-mode fault redirection from every exported access label to its
# published fixup through the real vector-entry path.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../compile-queue.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$here/Boot.S" -o "$out/Boot.o"
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
x64_swiftq_compile ld.lld -T "$here/probe.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/user-copy-probe.elf"

set +e
accel=tcg
cpu=Cascadelake-Server
if [ -w /dev/kvm ]; then
  accel=kvm
  cpu=host
fi

timeout 10s qemu-system-x86_64 \
  -accel "$accel" -cpu "$cpu" -smp 1 -m 128 -display none -nodefaults -monitor none -no-reboot \
  -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/user-copy-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :

if [ "$status" -ne 33 ]; then
  echo "qemu user-copy probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-USER-COPY-SHAPES' "$out/uart" >/dev/null
if grep -Fq 'X64-USER-COPY-FAILED' "$out/uart"; then
  echo "x64 user-copy probe reported failure" >&2
  exit 1
fi

echo "x64 user copies: shapes, user pages and exact fault recovery passed"
