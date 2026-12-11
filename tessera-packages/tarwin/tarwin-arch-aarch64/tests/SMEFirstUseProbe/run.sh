#!/bin/sh
# Execute the aarch64 lazy SME first-use probe on QEMU: EL0 begins with only
# the ordinary vector unit admitted, its first SME instruction traps through
# the real exception entry, the dispatcher admits SME in CPACR_EL1 and the
# same instruction then executes; streaming and ZA modes run without a second
# admission trap.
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
aarch64_swiftq_compile ld.lld -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/sme-first-use-probe.elf"

set +e
timeout 10s "${QEMU:-qemu-system-aarch64}" \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/sme-first-use-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu SME first-use probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'AARCH64-SME-FIRST-USE-ABSENT' "$out/qemu.log" >/dev/null; then
  echo "aarch64 SME first use: NOT RUN, this QEMU's CPU has no FEAT_SME2" >&2
  [ "${TARWIN_REQUIRE_SME:-0}" = 1 ] && exit 1
  exit 0
fi
grep -Fx 'AARCH64-SME-FIRST-USE' "$out/qemu.log" >/dev/null

echo "aarch64 SME first use: one exact trap admitted streaming and ZA execution"
