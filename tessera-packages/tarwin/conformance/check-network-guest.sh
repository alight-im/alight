#!/bin/sh
# Boot the conformance guest on aarch64, x64 and rv64 under QEMU with the
# on-target Network-suite cases (§34.1) and score every capture with the
# adapter's transcript parser (guest/run-plan.sh). The packetdrill case runs
# the kernel's Embedded Swift TCP transport on the machine itself: inbound
# wire segments are encoded byte for byte, timers fire at exact Boot-time
# deadlines and every outbound transmit request is consumed in emission
# order. No emulator device model is interposed, so a missing, extra or
# malformed segment is a conformance failure rather than host-test noise.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec nice -n 10 sh "$here/guest/run-plan.sh" "network guest" net.packetdrill
