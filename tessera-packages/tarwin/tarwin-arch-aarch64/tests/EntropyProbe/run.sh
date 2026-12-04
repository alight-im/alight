#!/bin/sh
# Draw entropy on QEMU from both aarch64 sources of Tarwin section 5.2:
# RNDRRS, and the Arm TRNG firmware interface against a firmware stand-in
# at EL3 that can run dry, refuse, repeat itself or be another version.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=on,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -bios "$out/reset.bin" \
  -device loader,file="$out/entropy-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu entropy probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-ENTROPY' "$out/qemu.log" >/dev/null

echo "aarch64 entropy: RNDRRS and the TRNG firmware interface filled seeds; dry, refusing, stuck and foreign firmware handled"
