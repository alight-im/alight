#!/bin/sh
# Execute fixed-bitmap aarch64 PMU overflow routing on QEMU's virt machine:
# two synchronously armed sampling counters arrive in one shared performance
# interrupt bitmap, each registered bit is ownership-proved and restarted,
# restart continuity repeats, the watchdog priority passes the ordinary
# priority mask and disarm is silent. The probe is assembly-only because the
# mechanism under test is the architecture-private machine contract.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${AARCH64_QEMU:-qemu-system-aarch64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "aarch64 PMU overflow routing: NOT RUN, no $qemu"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

clang --target=aarch64-none-elf -c "$here/Boot.S" -o "$out/Boot.o"
clang --target=aarch64-none-elf -c \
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

ld.lld -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/perf-overflow-probe.elf"

set +e
timeout 30s "$qemu" \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/perf-overflow-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu PMU overflow probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'AARCH64-PERF-OVERFLOW-ABSENT' "$out/qemu.log" >/dev/null; then
  echo "aarch64 PMU overflow routing: NOT RUN, this CPU model lacks two architected overflow-capable counters"
  exit 0
fi
if grep -E 'AARCH64-PERF-OVERFLOW-.*(FAILED|TIMEOUT)' "$out/qemu.log" >/dev/null; then
  echo "aarch64 PMU overflow probe reported failure" >&2
  exit 1
fi
grep -Fx 'AARCH64-PERF-OVERFLOW-EXACT' "$out/qemu.log" >/dev/null

echo "aarch64 PMU overflow routing: one shared bitmap, exact per-bit ownership, restart, priority and disarm passed"
