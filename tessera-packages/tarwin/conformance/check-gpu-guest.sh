#!/bin/sh
# Boot the conformance guest on aarch64, x64 and rv64 under QEMU with a plan of
# its on-target GPU cases (§22, the §34.1 GPU suite) and Ember on the
# paravirtual GPU (milestone W4), and score every capture with the adapter's
# transcript parser and the controller's checkers (guest/run-plan.sh). The
# cross-processor cases (fence waiters, the queue transport, Ember's device
# model) need at least two processors.
#
# `gpu.doorbell-revocation` runs on the aarch64 machine alone. A doorbell page
# is write-only only over a device model that takes every access (decision
# GP-044), so its case puts a kernel and a client beneath the image with the
# page unbacked at stage 2; the image boots at a level that can host them
# on aarch64 only (decision GP-046).
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
nice -n 10 sh "$here/guest/run-plan.sh" "gpu guest" \
    gpu.memory-charging gpu.device-local-aperture gpu.fences gpu.address-spaces \
    gpu.user-mode-queues gpu.presentation-deadline device.ember-paravirtual-gpu
TARWIN_GUEST_ARCHS=aarch64 exec nice -n 10 sh "$here/guest/run-plan.sh" "gpu doorbell guest" \
    gpu.doorbell-revocation
