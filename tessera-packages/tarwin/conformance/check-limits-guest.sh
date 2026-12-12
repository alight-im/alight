#!/bin/sh
# Boot the conformance guest on aarch64, x64 and rv64 under QEMU with a plan of
# its on-target §32 limit cases and score every capture with the adapter's
# transcript parser and the controller's §32 checker (guest/run-plan.sh).
# Each case measures its limit alone and from every processor at once.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec nice -n 10 sh "$here/guest/run-plan.sh" "limits guest" \
    limits.cpus limits.physical-memory limits.numa-nodes limits.processes limits.threads-default limits.threads-policy \
    limits.handles-default limits.handles-policy limits.channel-bytes \
    limits.channel-handles limits.queue-default limits.queue-option \
    limits.port-packets limits.ring-range-and-power-of-two limits.mappings \
    limits.memory-object-bytes limits.timers limits.virtual-machines limits.vcpus \
    limits.probe-instructions limits.probe-map-entries
