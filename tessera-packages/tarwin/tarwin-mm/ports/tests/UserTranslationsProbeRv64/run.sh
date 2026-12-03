#!/bin/sh
# Run a user address space whose translations TarwinMM maintains (Tarwin
# section 13) on an rv64 hart with translation on: QEMU's virt machine, the
# kernel in S-mode under the machine's firmware, a few instructions in
# U-mode. Every fault U-mode takes is decoded by the architecture package
# and answered by TarwinMM's fault path, whose outcome is written into real
# Sv48 tables through TarwinMMPorts.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=${USER_TRANSLATIONS_PROBE_OUT:-$(mktemp -d)}
[ -n "${USER_TRANSLATIONS_PROBE_OUT:-}" ] || trap 'rm -rf "$out"' EXIT HUP INT TERM
mkdir -p "$out"

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-riscv64 \
  -machine virt -cpu rv64 -accel tcg -smp 1 -m 256M -nodefaults -nographic \
  -serial stdio -monitor none -kernel "$out/user-translations-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
tr -d '\r' <"$out/qemu.log" >"$out/console.log"
cat "$out/console.log"
if [ "$status" -ne 0 ]; then
  echo "qemu rv64 user-translations probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'TARWIN-MM-USER-TRANSLATIONS-RV64' "$out/console.log" >/dev/null

echo "rv64 user translations: U-mode faults are resolved into real tables beside the kernel's half, large pages merge and split, and revoked translations fault again"
