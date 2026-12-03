#!/bin/sh
# Section 18.3 on two CPUs: a live page-table edit made on one CPU, with the
# package's inner-shareable invalidation, is what the other CPU translates
# through as soon as the sequence ends. A control that invalidates on the
# editing CPU alone leaves the other one with the old translation, so the
# checks would notice a broadcast that did not broadcast.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 180s qemu-system-aarch64 \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg,thread=multi -smp 2 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/shootdown-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu shootdown probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'AARCH64-SHOOTDOWN' "$out/qemu.log" >/dev/null

echo "aarch64 TLB shootdown: broadcast invalidation of live edits reached a second CPU sharing the address space"
