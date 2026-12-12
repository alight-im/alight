#!/bin/sh
# Extended hosted user-mode kernel conformance population: the implemented
# acceptance-catalog device, power, probe, exact-limit and trace cases the
# bounded core gate deliberately does not carry. Every case still boots a
# fresh production TarwinArchHostedMachine and writes the same strict hosted
# evidence envelope. The one mandatory argument is the empty work directory
# the host-suite runner publishes the evidence from.
set -eu
: "${1:?usage: sh check-hosted-kernel-extended-conformance.sh <empty-work-directory>}"
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

hosted_kernel_invocation=check-hosted-kernel-extended-conformance.sh
hosted_kernel_population=extended
hosted_kernel_cases='power.10000-cycles
power.connected-standby
power.wake
power.thermal
device.dma-isolation
device.interrupts
device.restart-under-load
device.hotplug-removal
probes.verifier-positive
probes.verifier-negative
probes.hooks
limits.physical-memory
limits.numa-nodes
limits.processes
limits.threads-default
limits.threads-policy
limits.handles-default
limits.handles-policy
limits.channel-bytes
limits.channel-handles
limits.queue-default
limits.queue-option
limits.port-packets
limits.ring-range-and-power-of-two
limits.mappings
limits.memory-object-bytes
limits.timers
limits.virtual-machines
limits.vcpus
limits.probe-instructions
limits.probe-map-entries
trace.log-filter-ring
trace.per-cpu-events
trace.user-ring
trace.monotonic
trace.counters-ownership
trace.counter-callchains
trace.panic-warm-reset'
hosted_kernel_script_dir=$here
. "$here/hosted-kernel-conformance-common.sh"
