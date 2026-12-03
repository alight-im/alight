#!/bin/sh
# Boot the conformance guest on aarch64, x64 and rv64 under QEMU with a plan of
# its on-target case of the §34.1 Boot and update suite and score every
# capture with the adapter's transcript parser and the controller's checker
# (guest/run-plan.sh). The case runs TarwinBoot's slot selection, confirmation,
# update arming and refusal charge over a protected variable held in guest
# memory that loses power at every write; no firmware variable or TPM holds
# it and no boot set is entered.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec nice -n 10 sh "$here/guest/run-plan.sh" "boot guest" boot.ab-fallback
