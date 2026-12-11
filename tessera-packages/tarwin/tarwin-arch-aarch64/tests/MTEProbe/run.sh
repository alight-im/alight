#!/bin/sh
# Execute the MTE primitive and context-switch probe on QEMU.  The probe is
# assembly-only because tagged-memory translation setup and the synchronized
# state are inside architecture-private assembly; semihosting is only the
# harness exit path.  A CPU without MTE is reported as NOT RUN unless
# TARWIN_REQUIRE_MTE=1.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
. "$here/../compile-queue.sh"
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

aarch64_swiftq_compile ld.lld -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/mte-probe.elf"

set +e
timeout 30s "${QEMU:-qemu-system-aarch64}" \
  -machine virt,gic-version=3,secure=off,virtualization=on,mte=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/mte-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu MTE probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'AARCH64-MTE-ABSENT' "$out/qemu.log" >/dev/null; then
  echo "aarch64 MTE primitives/context switch: NOT RUN, this QEMU's CPU has no FEAT_MTE2" >&2
  [ "${TARWIN_REQUIRE_MTE:-0}" = 1 ] && exit 1
  exit 0
fi
grep -Fx 'AARCH64-MTE-PRIMITIVES-CONTEXT-SWITCH' "$out/qemu.log" >/dev/null

echo "aarch64 MTE: allocation-tag primitives, fault-status primitives and context-switch synchronization passed"
