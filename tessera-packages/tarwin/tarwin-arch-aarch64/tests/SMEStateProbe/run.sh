#!/bin/sh
# Execute the real aarch64 lazy SME2 streaming-vector, ZA and ZT0 state
# primitives on QEMU. The probe is assembly-only because those primitives are
# architecture-private assembly; semihosting is only the harness exit path.
# A CPU without SME2 is reported as NOT RUN unless TARWIN_REQUIRE_SME=1.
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

aarch64_swiftq_compile ld.lld -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/sme-state-probe.elf"

set +e
timeout 30s "${QEMU:-qemu-system-aarch64}" \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/sme-state-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu SME state probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'AARCH64-SME-ABSENT' "$out/qemu.log" >/dev/null; then
  echo "aarch64 SME state primitives: NOT RUN, this QEMU's CPU has no FEAT_SME2" >&2
  [ "${TARWIN_REQUIRE_SME:-0}" = 1 ] && exit 1
  exit 0
fi
grep -Fx 'AARCH64-SME-STATE-ROUNDTRIP' "$out/qemu.log" >/dev/null

echo "aarch64 SME state: streaming z/p, ZA, ZT0, SVCR and invalid-mode round trips passed"
