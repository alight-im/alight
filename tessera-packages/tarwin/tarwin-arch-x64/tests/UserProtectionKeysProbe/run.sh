#!/bin/sh
# Execute the real x64 user-entry, exception-return and machine-context objects
# against architectural user protection keys in QEMU. The harness supplies only
# composition-owned machine state; the measured evidence is exact PKRU context
# preservation, keyed leaf read/write/access-disable faults, WRPKRU reopening
# and execution of a key-disabled code page.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../compile-queue.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
accel=${TARWIN_X64_PROBE_ACCEL:-tcg}
cpu=Cascadelake-Server,+pku
if [ -z "${TARWIN_X64_PROBE_ACCEL:-}" ] && [ -w /dev/kvm ]; then
  accel=kvm
fi
[ "$accel" = kvm ] && cpu=host

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 user protection keys: NOT RUN, no $qemu"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$here/Boot.S" -o "$out/Boot.o"
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
x64_swiftq_compile ld.lld -T "$here/probe.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/user-pku-probe.elf"

set +e
timeout 10s "$qemu" \
  -accel "$accel" -cpu "$cpu" -smp 1 -m 128 -display none -nodefaults -monitor none -no-reboot \
  -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/user-pku-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :

# isa-debug-exit returns ((value << 1) | 1): 0x10 is 33 on the pass path.
if [ "$status" -ne 33 ]; then
  echo "qemu user-protection-key probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-USER-PKRU-CONTEXT-EXACT' "$out/uart" >/dev/null
grep -Fx 'X64-USER-PKU-EXACT' "$out/uart" >/dev/null
if grep -Fq 'X64-USER-PKU-FAIL' "$out/uart"; then
  echo "x64 user-protection-key probe reported failure" >&2
  exit 1
fi

echo "x64 user protection keys: exact PKRU context, keyed leaf faults and execution passed"
