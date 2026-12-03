#!/bin/sh
# Boot the conformance guest on aarch64, x64 and rv64 under QEMU with a plan of
# its on-target Power-suite case (§34.1) and score every capture with the
# adapter's transcript parser and the controller's power-cycle checker
# (guest/run-plan.sh). The guest runs the kernel's suspend path on the
# machine's own processors, wake timer and interrupt controller, so each of
# the 10,000 cycles is a real entry into and return from the processors' idle
# state; an emulated machine shows nothing about drain, memory self-refresh or
# device power states.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec nice -n 10 sh "$here/guest/run-plan.sh" "power guest" power.10000-cycles
