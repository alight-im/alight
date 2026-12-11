#!/bin/sh
# Execute the aarch64 hard-lockup watchdog source on QEMU's virt machine:
# PMUv3 counter discovery, the exact configure and arm programming with its
# read-back proofs, overflow delivery as the performance-monitor interrupt
# through the real vector entry, the claim attribution restart sequence,
# delivery across a priority mask ordinary interrupts cannot pass and the
# silence disarm guarantees. The probe is assembly-only because the mechanism
# under test is the architecture-private machine contract; semihosting is the
# harness output path.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
. "$here/../compile-queue.sh"
qemu=${AARCH64_QEMU:-qemu-system-aarch64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "aarch64 hard lockup: NOT RUN, no $qemu"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

aarch64_swiftq_compile clang --target=aarch64-none-elf -c "$here/Boot.S" -o "$out/Boot.o"
aarch64_swiftq_compile clang --target=aarch64-none-elf -c \
  "$root/Sources/TarwinArchAarch64Asm/Entry.S" -o "$out/Entry.o"

cat >"$out/layout.ld" <<'EOF'
ENTRY(_start)
SECTIONS {
  . = 0x40080000;
  .text : { *(.text.boot) *(.text*) }
  .rodata : { *(.rodata*) }
  .data : { *(.data*) }
  .bss : { *(.bss*) *(COMMON) }
}
EOF

aarch64_swiftq_compile ld.lld -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/hardlockup-probe.elf"

set +e
timeout 30s "$qemu" \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/hardlockup-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu hard-lockup probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'AARCH64-HARDLOCKUP-ABSENT' "$out/qemu.log" >/dev/null; then
  echo "aarch64 hard lockup: NOT RUN, this CPU model has no architected overflow-capable cycle counter"
  exit 0
fi
if grep -E 'AARCH64-HARDLOCKUP-.*(FAILED|TIMEOUT)' "$out/qemu.log" >/dev/null; then
  echo "aarch64 hard-lockup probe reported failure" >&2
  exit 1
fi
grep -Fx 'AARCH64-HARDLOCKUP-EXACT' "$out/qemu.log" >/dev/null

echo "aarch64 hard lockup: discovery, exact programming, overflow delivery, claim restart, priority band and disarm passed"
