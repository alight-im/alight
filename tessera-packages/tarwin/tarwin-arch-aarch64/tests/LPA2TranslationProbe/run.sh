#!/bin/sh
# Execute Tarwin's FEAT_LPA2 translation regime on QEMU's page-table walker
# (Tarwin sections 13.1 and 13.2, decision AA-059): TCR_EL2.DS set, a 2^52
# kernel half, a 64 GiB level-one direct-map block, 52-bit-format leaves in
# both halves and range invalidation with the 64 KiB base the regime has.
#
# It needs a qemu-system-aarch64 whose `-cpu max` has FEAT_LPA2 for the
# 16 KiB granule (QEMU 7.0 and later); an older one is reported and fails.
# The machine has 65 GiB of unreserved RAM so that a frame exists in the
# second 64 GiB block; only the pages the probe touches are ever backed.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s "${QEMU:-qemu-system-aarch64}" \
  -machine virt,gic-version=3,secure=off,virtualization=on,memory-backend=ram \
  -object memory-backend-ram,id=ram,size=65G,reserve=off \
  -cpu max -accel tcg -smp 1 -m 65G -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/lpa2-translation-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu LPA2 translation probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'FAIL ab' "$out/qemu.log" >/dev/null; then
  echo "this qemu-system-aarch64 has no FEAT_LPA2 for the 16 KiB granule; the probe needs QEMU 7.0 or later" >&2
  exit 1
fi
grep -Fx 'AARCH64-LPA2-TRANSLATION' "$out/qemu.log" >/dev/null

echo "aarch64 LPA2 translation: 52-bit kernel half, 64 GiB direct-map block, 52-bit-format leaves and range invalidation passed"
