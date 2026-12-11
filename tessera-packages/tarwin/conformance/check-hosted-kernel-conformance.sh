#!/bin/sh
# Core hosted user-mode kernel conformance population. Each selected case
# boots a fresh production TarwinArchHostedMachine and writes the strict
# driver-owned hosted evidence envelope. The one mandatory argument is the
# empty work directory the evidence remains in for the host-suite runner to
# publish, exactly as for every compile-bearing validation script the runner
# hands a work directory.
set -eu
: "${1:?usage: sh check-hosted-kernel-conformance.sh <empty-work-directory>}"
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

# Object enforcement, the IPC channel/port/ring/call population, syscall
# dispatch origin and user-copy validation, the implemented scheduling and
# time population, the complete memory, allocator, loader and security
# behavior populations, the whole boot-and-update behavior set and the exact
# CPU limit are the core user-mode population. Device, power, probe, trace
# and deep-limit cases are the separate extended population so the recurring
# core gate remains bounded.
hosted_kernel_invocation=check-hosted-kernel-conformance.sh
hosted_kernel_population=core
hosted_kernel_cases='objects.handle-lifetime
objects.types-rights-signals
ipc.ring
ipc.channel
ipc.port
ipc.call
ipc.cancel
ipc.peer-death
hosted.syscall.dispatch-origin-arguments
hosted.syscall.user-copy-fault-isolation
sched.precedence-starvation
sched.fairness
sched.inheritance-donation
sched.work-interval
sched.heterogeneous-placement
sched.kernel-floating-point
sched.lazy-extended-vector
sched.preemption-critical-section
sched.deadline-admission-budget
time.clock-page
time.timer-deadlines
memory.cow
memory.file
memory.compression-swap
memory.purge-jetsam
memory.large-pages
memory.tags
memory.sva
allocator.type-isolation
allocator.zero-tag-quarantine
allocator.failure
loader.relocations
loader.image-integrity
loader.page-integrity
loader.expiry-revocation
loader.train-target
loader.trust-state
security.control-flow
security.shadow-stack
security.return-control-flow
security.indirect-control-flow
security.code-pointer-integrity
security.speculation-cpu-model
security.capability-only
security.measured-firmware
security.cpu-admission
security.user-memory
security.gated-writer
security.key-isolation
security.attestation-challenge
boot.ab-fallback
boot.rollback
boot.recovery
boot.soft-reboot
boot.live-update
limits.cpus'
hosted_kernel_script_dir=$here
. "$here/hosted-kernel-conformance-common.sh"
