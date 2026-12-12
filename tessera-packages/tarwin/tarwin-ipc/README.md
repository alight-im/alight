# tarwin-ipc

Channels, completion ports, rings, synchronous service calls, large
copy-on-write transfers, kernel object spaces, boot-service wiring and the
section 34.2 round-trip gate (Tarwin section 16). Everything below the
user-wire modules is fixed caller-pinned storage: no IPC mechanism allocates,
compacts or scans capacity on a hot path, and every module that enters a
kernel image compiles as freestanding Embedded Swift with heap allocation
disabled for aarch64, x64 and rv64 (`check-embedded.sh` in each package).
Host tests exercise mechanism evidence only; they do not demonstrate a booted
Tarwin kernel.

## User-wire modules

`TarwinIPC` carries the wire contracts the rest of the train shares: the
channel message and queue formats, the ring format (64-byte stride records,
power-of-two entry counts to 65,536, the exact required-length validation of
`PortRingCreate`), completion-port packets, service wire encoding and
validation, fixed bucket storage, port credits and submission records.
`TarwinIPCChannels` carries the blocking channel-call machinery: service
parking, parked-receiver waiters, active service-call reservations, bindings
and the direct-switch donation path. `TarwinIPCObservers` carries the system
call providers over them: `Port.create`/`post`/`cancel`, `Port.wait`/`enter`,
observer and timer calls, and the service reply forms including the waiting
`Service.reply` of section 16.4 — bit 63 of the sixth word replies and then
returns the next request in the same buffers in one kernel entry.

## Kernel object spaces

`kernel` (`TarwinIPCKernel`) holds the native kernel's IPC objects in fixed
pools whose storage the composition pins at boot: `KernelChannelSpace`,
`KernelPortSpace`, `KernelServiceSpace`, `KernelObserverSpace` and
`KernelTimerSpace`, each joined to its system-call providers by a context
(`KernelChannelContext`, `KernelPortContext`, `KernelServiceContext`). A close
that releases other objects is carried out in bounded steps outside the
releasing locks, and a destroyed object's storage is reused only after the
object space's read epoch. `KernelChannelSpace` forms a standard channel over
the fixed 1,024-entry prefix of its maximum-depth queue storage and an
extended channel over the whole 65,536-entry depth a specification-sized
composition pins, so creator-selected depth is an exact creation-time
property rather than a resize or a scan. `KernelRingPortContext` and
`KernelRingChannelWork` run channel write/read records of a submission ring
to completion in the completion ring, `KernelRingPolling` composes the
dedicated-CPU polling grants of section 10.5 with exact revocation, and
`KernelDirectSchedulerBridge` carries synchronous-call donation onto the
scheduler's direct-switch boundary. A thread sleeping in `Port.wait` is
cancelled when the name it waits through is closed; each completion wakes
exactly one sleeper, and a woken thread that takes nothing passes its wake
on. Channel buffer bytes are charged to their writer through
`ChannelBufferAccounts`, one stamp per process slot, so footprint accounting
attributes queued bytes without walking queues.

## Large transfers

`large` (`TarwinIPCLarge`) carries the section 16.1 copy-on-write page
transfer for page-aligned payloads of at least 16 KiB. Capture geometry is
validated and the payload prepared outside channel serialization
(`Precapture`, `PrecapturingTransfers`), so a blocking call never parks while
holding the memory serialization; the snapshot itself is published through
the memory composition's exact capture owners, with rollback releasing the
backing acquisition exactly once. Synchronous `Channel.call` requests and
`Service.reply` responses that fall back to the channel path use the same
transfer, including replies to direct calls, while retaining exact
transaction validation, handle transfer, queue backpressure and snapshot
release ownership. `large/check-embedded.sh` compiles the module with the
memory-manager capture owners for all three targets.

## Rings over the memory manager

`ring-memory` (`TarwinIPCMemory`) is the memory manager's side of a
ring-backed port (section 10.5 rule 1, decision IP-083). `PortRingPins` is a
fixed pin table over caller-pinned storage with a kernel window nothing else
uses; mapping, unmapping and settlement go through the composition's
C-convention `PortRingMapping`. Releasing a pin is an any-context operation:
it publishes on the pin table's atomic release list and reaches the coalesced
`PortRingDrainWake` endpoint, whose first unrepresented post invokes the
memory worker's scheduler wake and nothing else. The memory worker runs
bounded `MemoryPortRingDrainWorker` turns — positive pin and page budgets,
each batch re-entering the memory serialization, the first entry of a batch
progressively admitted even when it alone exceeds the page budget — and a
still-pending backlog re-posts the endpoint so a bounded quantum can never
retire the only wake that can drain the remainder. Benchmarks prove a pin,
release and drain cost the same beside thousands of standing pins and beside
large rings.

## Boot services

`services` (`TarwinIPCServices`) carries kernel-started service wiring: the
boot service table and name registry, startup-object identity, the wiring
resolution that makes every service's entries reference only services already
registered, and the transactional early-service start (decision IP-102) in
which the child end is installed before anything is written, the startup
message is published before registration, and a failure of any step closes
both ends and leaves nothing half-visible so death attribution is never
ambiguous (IP-101). Kernel-object startup entries are object-admission
checked too: a bootstrap peer endpoint, whether open, consumed, terminally
closed or the end of the service currently booting, can be moved only by the
service-peer consumption edge and never as an ordinary ordinal object. A
completed chain also gives every bootstrap peer end its terminal owner
exactly once: endpoints consumed into startup messages are left to those
messages, while endpoints no service consumed are retired from death
attribution before the kernel closes their one boot-chain reference. The
registry's supervision handoff is one terminal constant-time
edge: it freezes the exact registration, consumed-endpoint and closed-endpoint
census init took over, makes boot-window lookup and mutation inert without a
slot scan, and lets the object lifecycle drop both boot-registry routing
words while preserving polling and buffer-account routing. Service event
readers, asynchronous clients and the service loop compose the same
fixed-storage discipline.

## The round-trip gate

`TarwinIPCRoundTrip` is the section 16.4 rule 4 and 34.2 workload written
against three system calls and a clock: 64-byte requests and replies, the
server answering every body byte incremented through the single-call
reply-and-receive form, the client measuring untimed warm-up calls then one
interval over the timed rounds. Trial values divide nanoseconds into
picoseconds at full width; a trial with any failure is not a measurement.
`RoundTripCapture` writes the canonical `.log` capture — the same version,
fields, order, units and decimal format on both systems — and
`RoundTripCaptureReading` is the exact parser the verdict reads back.
`linux/ping-pong.c` is the Linux baseline of each workload (one pipe pair,
one Unix socket pair, one futex word pair, both processes on one CPU),
`linux/run.sh` writes ten trials a workload, and `linux/compare.sh` answers
pass, fail or no-evidence for `ipc.pipe`, `ipc.unix-socket` and `ipc.futex`
in budget order through the full-width series-gate product ordering; missing,
malformed, inconsistent or substituted captures are no-evidence rather than
a pass or a measured regression. `linux/compare-tests.sh` proves the verdict
answers against fixture capture trees.
