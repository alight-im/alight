#!/bin/sh
# Boot the conformance guest on aarch64, x64 and rv64 under QEMU with a plan of
# its on-target GPU cases (§22, the §34.1 GPU suite) and the KMetal driver
# contract on the paravirtual GPU (milestone W4), and score every capture with the adapter's
# transcript parser and the controller's checkers (guest/run-plan.sh). The
# cross-processor cases (fence waiters, the queue transport, the paravirtual GPU's
# device model) need at least two processors.
#
# `gpu.doorbell-revocation` needs more of the machine. A doorbell page is
# write-only only over a device model that takes every access (decision
# GP-044), so its case puts a kernel and a client beneath the image with the
# page unbacked in the second-stage translation. The image boots at EL2 on
# the aarch64 board (decision GP-046), hosts a VS-mode kernel on the rv64
# board once the hart has the hypervisor extension (decision GP-057) and an
# SVM guest on the x64 board once the processor has SVM with nested paging
# (decision GP-058); this plan's machines turn both on.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
nice -n 10 sh "$here/guest/run-plan.sh" "gpu guest" \
    gpu.memory-charging gpu.device-local-aperture gpu.fences gpu.address-spaces \
    gpu.user-mode-queues gpu.presentation-deadline device.kmetal-paravirtual-gpu gpu.device-interface
TARWIN_GUEST_ARCHS=aarch64 nice -n 10 sh "$here/guest/run-plan.sh" "gpu doorbell guest" \
    gpu.doorbell-revocation
# QEMU spells the hypervisor extension `x-h` through 6.x and `h` from 7.0.
# TARWIN_QEMU_RV64_CPU overrides the processor for another emulator build.
rvcpu=${TARWIN_QEMU_RV64_CPU:-}
if [ -z "$rvcpu" ]; then
    major=$(qemu-system-riscv64 --version | sed -n 's/.*version \([0-9][0-9]*\)\..*/\1/p' | head -n 1)
    if [ -n "$major" ] && [ "$major" -lt 7 ]; then rvcpu='rv64,x-h=true'; else rvcpu='rv64,h=true'; fi
fi
TARWIN_GUEST_ARCHS=rv64 TARWIN_QEMU_HARDWARE="-cpu $rvcpu" nice -n 10 sh "$here/guest/run-plan.sh" \
    "gpu doorbell guest" gpu.doorbell-revocation
# The x64 image hosts its world with SVM and nested paging. The emulated
# processor has both whatever the host's processor is, so the run does not
# depend on it.
TARWIN_GUEST_ARCHS=x64 TARWIN_QEMU_X64_ACCEL=tcg \
    TARWIN_QEMU_HARDWARE="-cpu ${TARWIN_QEMU_X64_CPU:-max,vendor=AuthenticAMD,svm=on,npt=on}" \
    exec nice -n 10 sh "$here/guest/run-plan.sh" "gpu doorbell guest" gpu.doorbell-revocation
