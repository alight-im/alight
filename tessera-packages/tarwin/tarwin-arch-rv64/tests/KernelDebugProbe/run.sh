#!/bin/sh
# Execute rv64 kernel-debug evidence on QEMU: both architectural environment
# breaks enter through the production trap object, are classified by the
# package's kernel-debug model, resume after their exact instruction length,
# and return values written through the debugger register-write path.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 300s qemu-system-riscv64 \
  -machine virt -cpu rv64 -accel tcg -smp 1 -m 256M -nodefaults -nographic \
  -serial stdio -monitor none -bios "$out/kernel-debug-monitor.elf" \
  -kernel "$out/kernel-debug-probe.elf" >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu kernel-debug probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'RV64-KERNEL-DEBUG-BREAK-INSTRUCTIONS' "$out/qemu.log" >/dev/null

echo "rv64 kernel debug: architectural break instructions classify, resume and mutate registers passed"
