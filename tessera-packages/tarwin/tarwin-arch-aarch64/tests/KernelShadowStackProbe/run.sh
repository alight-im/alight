#!/bin/sh
# Run Tarwin's kernel on aarch64 guarded control stacks (Tarwin section 8.3,
# FEAT_GCS) on QEMU: the shadow-stack page permission, turning the stack on,
# a forged return, a thread switch, the exception shadow stack and live user
# GCSPR_EL0 capture/restoration across a checked user call, syscall and return.
# While those traps are live the production guarded-control-chain walker proves
# kernel and user entries in the order hardware returns consume them, against
# independently saved link/assembly return evidence rather than against itself.
#
# The emulator is `$QEMU`, or `qemu-system-aarch64` from PATH. One whose
# `max` CPU has no FEAT_GCS or FEAT_S1PIE cannot run the probe: that is
# reported and is a failure only when TARWIN_REQUIRE_GCS=1.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$here/build.sh" "$out"

set +e
timeout 120s "${QEMU:-qemu-system-aarch64}" \
  -machine virt,gic-version=3,secure=off,virtualization=on \
  -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
  -serial none -monitor none -kernel "$out/kernel-shadow-stack-probe.elf" \
  -semihosting-config enable=on,target=native \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
if [ "$status" -ne 0 ]; then
  echo "qemu kernel shadow-stack probe exited with status $status" >&2
  exit 1
fi
if grep -Fx 'AARCH64-KERNEL-SHADOW-STACK-ABSENT' "$out/qemu.log" >/dev/null; then
  echo "aarch64 kernel shadow stack: NOT RUN, this QEMU's CPU has no FEAT_GCS with FEAT_S1PIE" >&2
  [ "${TARWIN_REQUIRE_GCS:-0}" = 1 ] && exit 1
  exit 0
fi
grep -Fx 'AARCH64-KERNEL-SHADOW-STACK' "$out/qemu.log" >/dev/null

echo "aarch64 kernel/user shadow stacks: kernel control flow and user GCSPR capture/restore passed"
