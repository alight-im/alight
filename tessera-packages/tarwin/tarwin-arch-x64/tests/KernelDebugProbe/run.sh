#!/bin/sh
# Execute the real x64 debug-register primitives in QEMU. The harness supplies
# only the privileged long-mode machine; the measured indexed accessors are
# Entry.S's production instructions, and hardware raises the breakpoint and
# watchpoint used to validate them.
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
x64_swiftq_compile ld.lld -T "$here/probe.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/kernel-debug-probe.elf"

set +e
accel=${TARWIN_X64_PROBE_ACCEL:-tcg}
cpu=qemu64
if [ -z "${TARWIN_X64_PROBE_ACCEL:-}" ] && [ -w /dev/kvm ]; then
  accel=kvm
  cpu=host
fi

timeout 10s qemu-system-x86_64 \
  -accel "$accel" -cpu "$cpu" -smp 1 -m 128 -display none -nodefaults -monitor none -no-reboot \
  -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/kernel-debug-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :

# isa-debug-exit returns ((value << 1) | 1): 0x10 is 33 on the pass path.
if [ "$status" -ne 33 ]; then
  echo "qemu kernel-debug probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-KERNEL-DEBUG-BREAK-STEP-AND-WATCH' "$out/uart" >/dev/null
if grep -Fq 'X64-KERNEL-DEBUG-FAIL' "$out/uart"; then
  echo "x64 kernel-debug probe reported failure" >&2
  exit 1
fi

echo "x64 kernel debug: production debug-register accessors, placed break, four single steps, execution breakpoint and write watchpoint passed ($accel)"
