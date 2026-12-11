#!/bin/sh
# Execute the aarch64 retired-instruction meter on QEMU's virt machine:
# counter discovery below the watchdog reservation, exact kernel-only event
# programming, free-running kernel measurement, exclusion of a much longer
# user-mode loop and the stopped-counter guarantee. The probe is
# assembly-only because the mechanism under test is the architecture-private
# machine contract; semihosting is the harness output path.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
. "$here/../compile-queue.sh"
qemu=${AARCH64_QEMU:-qemu-system-aarch64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "aarch64 instruction meter: NOT RUN, no $qemu"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

aarch64_swiftq_compile clang --target=aarch64-none-elf -c "$here/Boot.S" -o "$out/Boot.o"
aarch64_swiftq_compile clang --target=aarch64-none-elf -c \
  "$root/Sources/TarwinArchAarch64Asm/Entry.S" -o "$out/Entry.o"

cat >"$out/layout.ld" <<'LDEOF'
ENTRY(_start)
SECTIONS {
  . = 0x40080000;
  .text : { *(.text.boot) *(.text*) }
  .rodata : { *(.rodata*) }
  .data : { *(.data*) }
  .bss : { *(.bss*) *(COMMON) }
}
LDEOF

aarch64_swiftq_compile ld.lld -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/instruction-meter-probe.elf"

# QEMU implements the architected instruction-retirement event only when its
# precise instruction counter is enabled; a numeric shift selects that mode,
# while shift=auto selects QEMU's adaptive mode and leaves the event absent.
set +e
timeout 30s "$qemu" \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -icount shift=0 -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/instruction-meter-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu instruction-meter probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'AARCH64-INSTRUCTION-METER-ABSENT' "$out/qemu.log" >/dev/null; then
  echo "aarch64 instruction meter: NOT RUN, this CPU model has no spare architected instruction counter"
  exit 0
fi
if grep -E 'AARCH64-INSTRUCTION-METER-.*(FAILED|TIMEOUT)' "$out/qemu.log" >/dev/null; then
  echo "aarch64 instruction-meter probe reported failure" >&2
  exit 1
fi
grep -Fx 'AARCH64-INSTRUCTION-METER-EXACT' "$out/qemu.log" >/dev/null

echo "aarch64 instruction meter: discovery, exact programming, kernel counting, user exclusion and stopped counter passed"
