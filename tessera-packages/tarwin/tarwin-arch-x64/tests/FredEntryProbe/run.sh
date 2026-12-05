#!/bin/sh
# Execute the real x64 FRED event-entry and ERETU/ERETS return objects in QEMU.
# The harness supplies only composition-owned machine state; the measured paths
# are a ring-3 SYSCALL delivered through FRED, a nested kernel external
# interrupt returned by ERETS, a user external interrupt returned by ERETU,
# dispatch validating their exact architectural evidence, and restoration of
# the user integer/vector state.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../compile-queue.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
accel=${TARWIN_X64_PROBE_ACCEL:-tcg}
cpu=${TARWIN_X64_PROBE_CPU:-max,+lkgs,+fred}
if [ -z "${TARWIN_X64_PROBE_ACCEL:-}" ] && [ -w /dev/kvm ]; then
  accel=kvm
fi
[ "$accel" = kvm ] && cpu=host

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 FRED entry: NOT RUN, no $qemu"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$here/Boot.S" -o "$out/Boot.o"
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
x64_swiftq_compile ld.lld -T "$here/probe.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/fred-entry-probe.elf"

set +e
timeout 10s "$qemu" \
  -accel "$accel" -cpu "$cpu" -smp 1 -m 128 -display none -nodefaults -monitor none -no-reboot \
  -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/fred-entry-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :

# isa-debug-exit returns ((value << 1) | 1): 0x10 is 33 on the pass path
# and 0x12 is 37 when the simulator does not implement FRED.
if [ "$status" -eq 37 ] && grep -Fx 'X64-FRED-ENTRY-UNSUPPORTED' "$out/uart" >/dev/null; then
  echo "x64 FRED entry: NOT RUN, simulator CPU does not implement FRED"
  exit 0
fi
if [ "$status" -ne 33 ]; then
  echo "qemu FRED-entry probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-FRED-ENTRY-USER-ROUNDTRIP' "$out/uart" >/dev/null
if grep -Fq 'X64-FRED-ENTRY-FAIL' "$out/uart"; then
  echo "x64 FRED-entry probe reported failure" >&2
  exit 1
fi

echo "x64 FRED entry: syscall evidence, kernel ERETS/user ERETU external interrupts and integer/vector round trip passed ($accel)"
