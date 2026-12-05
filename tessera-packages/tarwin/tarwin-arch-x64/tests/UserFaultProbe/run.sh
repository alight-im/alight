#!/bin/sh
# Execute the real x64 exception-entry object against ring-3 faults in QEMU.
# The harness supplies only composition-owned machine state (segmentation, a
# TSS for the ring transition, the per-CPU block, the IDT and one first-user
# frame). The measured path is Entry.S saving each user fault frame through
# the legacy vector stubs, dispatch classifying and skipping the faulting
# instruction, and the common exit restoring the complete user context so the
# thread resumes after every fault with every register and its vector state
# exactly preserved.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../compile-queue.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
accel=${TARWIN_X64_PROBE_ACCEL:-tcg}
cpu=Cascadelake-Server
if [ -z "${TARWIN_X64_PROBE_ACCEL:-}" ] && [ -w /dev/kvm ]; then
  accel=kvm
fi
[ "$accel" = kvm ] && cpu=host

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 user fault: NOT RUN, no $qemu"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$here/Boot.S" -o "$out/Boot.o"
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
x64_swiftq_compile ld.lld -T "$here/probe.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/user-fault-probe.elf"

set +e
timeout 10s "$qemu" \
  -accel "$accel" -cpu "$cpu" -smp 1 -m 128 -display none -nodefaults -monitor none -no-reboot \
  -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/user-fault-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :

# isa-debug-exit returns ((value << 1) | 1): 0x10 is 33 on the pass path.
if [ "$status" -ne 33 ]; then
  echo "qemu user-fault probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-USER-FAULT-ROUNDTRIP' "$out/uart" >/dev/null
if grep -Fq 'X64-USER-FAULT-FAIL' "$out/uart"; then
  echo "x64 user-fault probe reported failure" >&2
  exit 1
fi

echo "x64 user faults: exact ring-3 frames, fault evidence and resumed user state passed"
