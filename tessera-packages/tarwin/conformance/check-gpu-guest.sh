#!/bin/sh
# Boot the conformance guest on aarch64, x64 and rv64 under QEMU with a plan of
# its on-target GPU cases (§22, the §34.1 GPU suite) and Ember on the
# paravirtual GPU (milestone W4), and score every capture with the adapter's
# transcript parser and the controller's checkers (guest/run-plan.sh). The
# cross-processor cases (fence waiters, the queue transport, Ember's device
# model) need at least two processors.
#
# `gpu.doorbell-revocation` is not in the plan: the guest image runs without
# an address space and over no trapping device model, so a write-only
# uncached mapping and its revocation cannot be shown there (decision
# GP-044), and the image has no case under that key.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec nice -n 10 sh "$here/guest/run-plan.sh" "gpu guest" \
    gpu.memory-charging gpu.device-local-aperture gpu.fences gpu.address-spaces \
    gpu.user-mode-queues gpu.presentation-deadline device.ember-paravirtual-gpu
