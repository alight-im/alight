#!/bin/sh
# Run a user address space whose translations TarwinMM maintains (Tarwin
# section 13) on a processor with translation on: QEMU's virt machine, the
# kernel at EL2, a few instructions at EL0. Every fault EL0 takes is decoded
# by the architecture package and answered by TarwinMM's fault path, whose
# outcome is written into real translation tables through TarwinMMPorts.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=${USER_TRANSLATIONS_PROBE_OUT:-$(mktemp -d)}
[ -n "${USER_TRANSLATIONS_PROBE_OUT:-}" ] || trap 'rm -rf "$out"' EXIT HUP INT TERM
mkdir -p "$out"

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/user-translations-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu user-translations probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'TARWIN-MM-USER-TRANSLATIONS' "$out/qemu.log" >/dev/null

echo "user translations: EL0 faults are resolved into real tables, large pages merge and split, and revoked translations fault again"
