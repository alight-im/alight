#!/bin/sh
# Execute the real aarch64 user-copy instruction sequences on QEMU: byte
# shapes, user-permission translation, PAN evidence and exact fault fixups.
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
aarch64_swiftq_compile ld.lld -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/user-copy-probe.elf"

set +e
timeout 10s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/user-copy-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu user-copy probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-USER-COPY-FAULTS' "$out/qemu.log" >/dev/null
if grep -Fq 'AARCH64-USER-COPY-DISPATCH-FAILED' "$out/qemu.log"; then
  echo "aarch64 user-copy probe reported dispatch failure" >&2
  exit 1
fi

echo "aarch64 user copies: shapes, PAN user permissions and exact fault fixups passed"
