#!/bin/sh
# Boot the conformance guest on aarch64, x64 and rv64 under QEMU with a plan of
# its on-target GPU cases (§22, the §34.1 GPU suite) and Ember on the
# paravirtual GPU (milestone W4), and score every capture with the adapter's
# transcript parser and the controller's checkers (guest/run-plan.sh). The
# cross-processor cases (fence waiters, the queue transport, Ember's device
# model) need at least two processors.
#
# `gpu.doorbell-revocation` runs on the aarch64 and rv64 machines. A doorbell
# page is write-only only over a device model that takes every access
# (decision GP-044), so its case puts a kernel and a client beneath the image
# with the page unbacked in the second-stage translation. The image boots at
# EL2 on the aarch64 board (decision GP-046) and hosts a VS-mode kernel on the
# rv64 board once the hart has the hypervisor extension, which this plan's
# machine turns on (decision GP-057); the x64 board gives the image nothing to
# put beneath itself.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
nice -n 10 sh "$here/guest/run-plan.sh" "gpu guest" \
    gpu.memory-charging gpu.device-local-aperture gpu.fences gpu.address-spaces \
    gpu.user-mode-queues gpu.presentation-deadline device.ember-paravirtual-gpu
TARWIN_GUEST_ARCHS=aarch64 nice -n 10 sh "$here/guest/run-plan.sh" "gpu doorbell guest" \
    gpu.doorbell-revocation
# QEMU spells the hypervisor extension `x-h` through 6.x and `h` from 7.0.
# TARWIN_QEMU_RV64_CPU overrides the processor for another emulator build.
rvcpu=${TARWIN_QEMU_RV64_CPU:-}
if [ -z "$rvcpu" ]; then
    major=$(qemu-system-riscv64 --version | sed -n 's/.*version \([0-9][0-9]*\)\..*/\1/p' | head -n 1)
    if [ -n "$major" ] && [ "$major" -lt 7 ]; then rvcpu='rv64,x-h=true'; else rvcpu='rv64,h=true'; fi
fi
TARWIN_GUEST_ARCHS=rv64 TARWIN_QEMU_HARDWARE="-cpu $rvcpu" exec nice -n 10 sh "$here/guest/run-plan.sh" \
    "gpu doorbell guest" gpu.doorbell-revocation
