#!/bin/sh
# Execute the aarch64 user-mode entry and system-call boundary on QEMU's virt
# machine: eret into EL0, svc #0 and a nonzero immediate on the real vector
# entry, exact scalar/vector frame capture, the full four-register result
# contract in x0...x3 at full width with argument registers intact, and exact
# user-context restoration across a kernel-side floating-point bracket that
# uses the whole vector lane, and PACIA evidence that kernel entry restores the
# machine-wide key bank while user return restores the process bank.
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
aarch64_swiftq_compile ld.lld -T "$out/layout.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/syscall-entry-probe.elf"

set +e
timeout 10s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/syscall-entry-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu syscall-entry probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-SYSCALL-ENTRY-USER-MODE' "$out/qemu.log" >/dev/null

echo "aarch64 syscall entry: user-mode execution and boundary passed"
