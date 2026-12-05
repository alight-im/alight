#!/bin/sh
# Execute the section 25.8 user-to-kernel mitigations of the real x64
# exception-entry object in QEMU, entering from ring 3 under every form of
# the entry speculation word. Under KVM on a CPU with IA32_SPEC_CTRL the
# probe also observes the IBRS values the entry and the return write.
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
x64_swiftq_compile ld.lld -T "$here/probe.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/speculation-probe.elf"

set +e
accel=${TARWIN_X64_PROBE_ACCEL:-tcg}
cpu=Cascadelake-Server
if [ -z "${TARWIN_X64_PROBE_ACCEL:-}" ] && [ -w /dev/kvm ]; then
  accel=kvm
fi
[ "$accel" = kvm ] && cpu=host

timeout 10s qemu-system-x86_64 \
  -accel "$accel" -cpu "$cpu" -smp 1 -m 128 -display none -nodefaults -monitor none -no-reboot \
  -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/speculation-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :

if [ "$status" -ne 33 ]; then
  echo "qemu speculation-entry probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-SPECULATION-ENTRY-EXACT' "$out/uart" >/dev/null
if grep -Fq 'X64-SPECULATION-ENTRY-FAIL' "$out/uart"; then
  echo "x64 speculation-entry probe reported failure" >&2
  exit 1
fi

echo "x64 speculation entry: every mitigation form entered from ring 3 with exact restore and stack balance ($accel)"
