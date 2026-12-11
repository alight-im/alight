#!/bin/sh
# Execute the aarch64 SPE profiling-buffer interrupt route on QEMU's virt
# machine: exact discovery, masked level-sensitive PPI installation, exact
# profiling/buffer programming, interrupt-time mask and PMBSR attribution,
# pointer/limit/status/control rearm before line completion, repeated restart,
# profiling-priority delivery across the ordinary mask and silent teardown.
# The probe is assembly-only because the mechanism under test is the
# architecture-private machine contract.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
. "$here/../compile-queue.sh"
qemu=${AARCH64_QEMU:-qemu-system-aarch64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "aarch64 SPE interrupt routing: NOT RUN, no $qemu"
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

aarch64_swiftq_compile ld.lld -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/spe-interrupt-probe.elf"

set +e
timeout 30s "$qemu" \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/spe-interrupt-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu SPE interrupt probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'AARCH64-SPE-INTERRUPT-ABSENT' "$out/qemu.log" >/dev/null; then
  echo "aarch64 SPE interrupt routing: NOT RUN, this CPU model has no admitted architectural statistical profiler"
  exit 0
fi
if grep -E 'AARCH64-SPE-INTERRUPT-.*(FAILED|TIMEOUT)' "$out/qemu.log" >/dev/null; then
  echo "aarch64 SPE interrupt probe reported failure" >&2
  exit 1
fi
grep -Fx 'AARCH64-SPE-INTERRUPT-EXACT' "$out/qemu.log" >/dev/null

echo "aarch64 SPE interrupt routing: masked install, full-buffer attribution, rearm ordering, priority and teardown passed"
