#!/bin/sh
# Run a user address space whose translations TarwinMM maintains (Tarwin
# section 13) on an x64 processor: QEMU's q35 machine, the kernel in ring 0
# in long mode, a few instructions in ring 3. Every fault ring 3 takes is
# decoded by the architecture package and answered by TarwinMM's fault
# path, whose outcome is written into real four-level tables through
# TarwinMMPorts.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=${USER_TRANSLATIONS_PROBE_OUT:-$(mktemp -d)}
[ -n "${USER_TRANSLATIONS_PROBE_OUT:-}" ] || trap 'rm -rf "$out"' EXIT HUP INT TERM
mkdir -p "$out"

sh "$here/build.sh" "$out"

rm -f "$out/uart"
set +e
timeout 120s qemu-system-x86_64 \
  -accel tcg -cpu max -smp 1 -m 256 -display none -nodefaults \
  -monitor none -no-reboot -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/user-translations-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :
# The debug exit device turns the harness's 0x10 into status 33.
if [ "$status" -ne 33 ]; then
  echo "qemu x64 user-translations probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'TARWIN-MM-USER-TRANSLATIONS-X64' "$out/uart" >/dev/null

echo "x64 user translations: ring 3 faults are resolved into real tables beside the kernel's half, large pages merge and split, and revoked translations fault again"
