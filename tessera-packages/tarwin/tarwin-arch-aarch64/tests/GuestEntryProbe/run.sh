#!/bin/sh
# Execute the real aarch64 guest entry and exit on QEMU's virt machine with
# virtualization on: a synchronous hypervisor-call exit and an asynchronous
# timer-interrupt exit, the exact register exchange, the host state that
# must come back and the cost of one round trip.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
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
ld.lld -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/guest-entry-probe.elf"

# icount makes the virtual time the round-trip measurement reads
# deterministic.
set +e
timeout 30s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -icount shift=0 -smp 1 -m 128M \
  -nodefaults -nographic -serial none -monitor none \
  -kernel "$out/guest-entry-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu guest-entry probe exited with status $status" >&2
  exit 1
fi
if grep -Fq 'AARCH64-GUEST-ENTRY-FAILED' "$out/qemu.log"; then
  echo "aarch64 guest-entry probe reported failure" >&2
  exit 1
fi
grep -Fx 'AARCH64-GUEST-ENTRY-EXACT' "$out/qemu.log" >/dev/null

echo "aarch64 guest entry: synchronous and asynchronous exits, register exchange and host state passed"
