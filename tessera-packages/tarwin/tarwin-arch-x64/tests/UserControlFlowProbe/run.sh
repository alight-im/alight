#!/bin/sh
# Execute user control-flow state across the real x64 syscall-entry and IRET
# user-return objects in QEMU. The harness supplies only composition-owned
# machine state and exact shadow-stack translation leaves; the measured path is
# Entry.S activating supervisor CET, publishing IA32_U_CET/IA32_PL3_SSP for a
# user thread, saving and restoring that state across ring-3 system calls.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../compile-queue.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
accel=${TARWIN_X64_PROBE_ACCEL:-tcg}
cpu=max,+cet-ss,+cet-ibt
if [ -z "${TARWIN_X64_PROBE_ACCEL:-}" ] && [ -w /dev/kvm ]; then
  accel=kvm
fi
[ "$accel" = kvm ] && cpu=host

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 user control flow: NOT RUN, no $qemu"
  exit 0
fi

# Distinguish an emulator that cannot describe the required CPU from a
# failure of the probe itself. A stopped QEMU stays alive until killed.
set +e
"$qemu" -machine q35 -cpu "$cpu" -accel "$accel" -nodefaults -display none \
  -monitor none -serial none -S </dev/null >/dev/null 2>&1 &
probe=$!
set -e
sleep 1
if kill -0 "$probe" 2>/dev/null; then
  kill "$probe" 2>/dev/null || true
  wait "$probe" 2>/dev/null || true
else
  wait "$probe" 2>/dev/null || true
  echo "x64 user control flow: NOT RUN, $("$qemu" --version | head -n 1) cannot describe the CET CPU"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$here/Boot.S" -o "$out/Boot.o"
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
x64_swiftq_compile ld.lld -T "$here/probe.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/user-control-flow-probe.elf"

set +e
timeout 10s "$qemu" \
  -accel "$accel" -cpu "$cpu" -smp 1 -m 128 -display none -nodefaults -monitor none -no-reboot \
  -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/user-control-flow-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :

# isa-debug-exit returns ((value << 1) | 1): 0x10 is 33 on the pass path.
if grep -Fx 'X64-USER-CONTROL-FLOW-ABSENT' "$out/uart" >/dev/null 2>&1; then
  echo "x64 user control flow: NOT RUN, this CPU has no supervisor CET shadow stacks and IBT"
  exit 0
fi
if [ "$status" -ne 33 ]; then
  echo "qemu user-control-flow probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-USER-CONTROL-FLOW-SYSCALL-ROUNDTRIP' "$out/uart" >/dev/null
if grep -Fq 'X64-USER-CONTROL-FLOW-FAIL' "$out/uart"; then
  echo "x64 user-control-flow probe reported failure" >&2
  exit 1
fi

echo "x64 user control flow: supervisor CET activation, user shadow CALL/RET, legal IBT target and exact syscall capture/restoration passed ($accel)"
