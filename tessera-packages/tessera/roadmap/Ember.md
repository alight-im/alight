# Ember 1 — GPU, accelerator and media API

> **Superseded.** Tessera's GPU API is Metal, implemented by KMetal
> (`kios/KMetal`), and the GPU driver contract is KMetal's `MTL4Driver`
> protocols (`kios/KMetal/ARCHITECTURE.md`), not this document
> (Tarwin.md TW-050, DeviceKit.md DK-D15, TarwinHosted.md HS-013).
> Tarwin.md section 22 states the Tarwin-side driver contract those
> protocols compose. Nothing below is normative for Tarwin or DeviceKit any longer; the
> text is kept as the record of what the packages written against it
> implemented.

Ember is Tessera's graphics and accelerator API. Applications, KiraUI and
MosaicDisplay use Ember; they never open device nodes or call DeviceKit's
driver operations directly. This document is the normative contract between
Ember, the GPU-family drivers beneath it, and the kernel mechanisms in
Tarwin.md section 22. It does not make any host GPU API part of Tessera:
Metal, Vulkan, CUDA and vendor firmware interfaces are implementation details
of a backend or a hosted test environment, never the device contract.

## 1. Trust boundary

1. Ember executes in the client process. It validates API arguments, encodes
   commands and manages API objects, but it is not a security boundary for
   another process.
2. The GPU driver executes in its own DeviceKit slot. It is the authority for
   device context state, firmware communication, memory residency, queue
   scheduling, reset and recovery.
3. Tarwin enforces object lifetime, memory charging, DMA isolation, shared
   virtual addressing, fence rights, doorbell grants, work intervals and
   process entitlements. A driver MUST use those kernel proofs rather than
   trusting process IDs, local object IDs, shared-memory bytes or GPU virtual
   addresses supplied by a client.
4. Device-local object IDs are local to one authenticated context. They are
   never capabilities, host addresses, GPU physical addresses or stable across
   process death, context reset, slot restart or epoch changes.

## 2. Devices and family backends

An adapter is one GPU or accelerator function isolated by DeviceKit. It has a
family code, revision, engine set, memory model, firmware interfaces and a
capability set. Family backends compile Tessera GPU or accelerator programs
into the device's verified binary format. A driver MUST NOT contain a shader
or accelerator compiler and MUST NOT accept source text, intermediate IR or
unverified machine code for execution.

The paravirtual GPU is a device contract, not a backend for another operating
system's API. Its first presentation profile is the checked clear/blit/present
profile in `tessera-packages/tarwin/tarwin-gpu/MosaicDisplay.md`; unsupported shader, compression,
blending, scanout and command features fail negotiation rather than falling
back.

## 3. Objects and lifetimes

Ember objects are client API references backed by driver objects or kernel
objects. Buffers, textures, command buffers, command queues, pipelines,
fences, shared events, video sessions, compute pipelines and device contexts
all have explicit destruction or release semantics. Closing the last client
reference does not release device memory until all GPU work, CPU mappings,
compositor sampling and DMA mappings have drained.

An object exported to another process is exported with explicit rights. The
receiving driver resolves it against the recipient context and the object's
kernel or registry lifetime, never against a numerical ID alone.

## 4. Contexts

A context binds one client process, one adapter, one device epoch and the
client's entitlement set. Context creation fails when the process lacks the
entitlement for the requested operation class, when the adapter does not
support a required feature, or when the DeviceKit slot is being replaced.
Reset, driver restart, process death and device removal invalidate the epoch;
a stale command, completion or mapping MUST NOT affect a replacement context.

## 5. Command encoding

Commands are encoded by Ember or by a family backend's verified encoder.
Ember validates API-visible state before encoding; the driver validates every
device-visible command again after copying it out of shared memory. A command
that references memory does so through a GPU virtual address or local object
binding established for that context. It never carries a kernel handle, host
pointer or physical address.

## 6. Observability

Ember and GPU drivers expose counters for queue submissions, completions,
faults, memory pressure, resets, presentation latency and power-state
transitions. Counters are per adapter and per context where the device can
attribute them honestly; otherwise they are adapter-wide and labeled so.

### 6.4 Log lists

Logging uses subsystem/category/level entries controlled by ordered log
lists. A list may enable, disable or sample one exact subsystem/category/level
triple. The first matching entry wins; an entry with no match is disabled.
Checking a disabled entry MUST cost one comparison in the steady state: no
string formatting, allocation, IPC or lock acquisition may occur before that
comparison. Enabling a category must not disclose another process's memory,
command payload or protected content.

## 7. Memory model

1. System memory backing GPU objects is a Tarwin Memory object charged to the
   owning process and pinned for device access through DmaBuffer mappings.
2. Device-local memory is memory inside a trusted device aperture. CPU-visible
   device-local memory may be mapped only inside the resizable-BAR window and
   only after the driver registered the exact physical object with the kernel.
3. Aliases share the same allocation and charge. Export, import, CPU mapping,
   GPU mapping, sparse binding and presentation do not charge the bytes again.
4. Memory is not publishable to a device before its process charge succeeds.
   Retirement of the charge requires all CPU mappings, GPU mappings, DMA
   translations, scanout uses and device execution references to drain first.
5. A GPU translation is never both writable and executable. Device reads or
   executable fetches require device-read DMA access; device writes require
   device-write DMA access. Access direction is device access, not CPU access.

## 8. Address spaces

Each process context has one or more GPU address spaces owned by the driver.
Driver-managed address spaces use device page tables or firmware-managed
translation controlled by the driver. The driver validates every virtual
address against the context's live bindings before execution. The kernel
translation table proves the charged allocation, exact backing, process,
context, device, slot epoch, access permissions and non-overlapping virtual
range before the driver may program a translation; hardware invalidation is
complete before that translation leaves the table.

### 8.1 Shared virtual addressing

Shared virtual addressing is optional hardware capability. When negotiated,
Tarwin binds the process's CPU page tables to the device's PASID (substream on
SMMUv3) and services PRI/ATS device page requests with the same permissions,
backing, compression and swap rules as a CPU fault. A driver MUST NOT use SVA
as a substitute for object admission: commands still reference objects
admitted to the context, and teardown still follows the PASID retirement order
of Tarwin.md sections 13.12 and 19.4. Where SVA is absent or revoked, the
driver uses its own GPU address spaces; there is no silent fallback that
changes memory coherence or isolation.

## 9. Buffers and textures

Buffers are linear byte ranges. Textures have a format, dimensions, sample
count, usage set, memory layout and, where the family supports it, compression
or sparse metadata. Scanout, sharing, rendering, blit source, blit destination,
video reference and protected usage are explicit capabilities. A usage absent
from the object fails command validation.

## 10. Residency and sparse binding

Resident memory has device-visible backing. Sparse resources bind and unbind
fixed-size regions atomically with respect to device execution. Unbacked reads
fault or return the family-specified zero value only when that behavior was
negotiated; writes to unbacked regions fault. A binding change cannot reuse a
physical page while old translations remain in a device or IOMMU cache.

## 11. Synchronization

Ember synchronization is timeline based. Binary semaphores and events are
timeline points. CPU-visible shared events are Tarwin fences. A queue or
device engine may wait for or signal a timeline value, but queueing work does
not itself prove completion. Only the exact completion of that work may
advance the exported fence.

Fence waits propagate the waiting thread's QoS to the driver's completion
threads through Tarwin's fence donation mechanism. Drivers MUST complete or
fail timelines during reset and teardown; they MUST NOT leave a waiter
indeterminate forever.

## 12. Shared events

A shared event has a 64-bit monotonically advancing value. CPU signaling
requires the fence's Signal right; waiting requires Wait. Export preserves the
same timeline and may reduce rights but never expands them. Device completion
handling writes the coherent value before waking waiters.

## 13. Command submission

Submission is explicit: commands are not executed because they were written
to a shared cache line, because a local object happens to exist, or because a
deadline passed. User-mode submission uses section 29.4. Mediated submission
copies commands into driver-private memory before validation. Both forms are
serial per queue unless the family contract explicitly documents concurrent
lanes.

## 14. Queues and priorities

Queues have engine class, priority, process ownership and a work-interval or
deadline binding where applicable. Priority changes never reorder work already
consumed by the device. Real-time or low-latency presentation queues require
their entitlements and remain subject to admission control and thermal
limits.

## 15. Faults and recovery

GPU memory faults, command errors, firmware faults and hangs are reported with
the smallest honest scope: command, queue, context, engine or device. Recovery
is per hardware context where possible, then engine, then whole device. An
indeterminate submission is never retried in place. The driver quarantines
affected memory and completions, signals failure on exact timelines, drains
GPU/CPU/scanout references, and rebinds clients under a fresh epoch.

## 16. Memory accounting

Every byte allocated on behalf of a process is charged to that process before
publication. Device-local memory, system memory, firmware-resident images and
protected memory all count once per unique allocation. The driver reports
adapter memory pressure honestly; it does not hide memory in shared pools to
defeat jetsam or job limits.

## 17. Performance counters

Performance counters are device resources. Access requires the relevant
profiler entitlement and is scoped to a context only when the hardware can
isolate context attribution. Adapter-wide counters can reveal other clients'
activity and therefore require the broader profiling entitlement.

## 18. Capture and debugging

Frame capture records API commands and object metadata, not another process's
memory. Shader debugging is available only for binaries built with debug
information and only to the process or tool entitled to inspect them. Release
system builds do not expose arbitrary GPU memory readback interfaces.

## 19. Color and formats

Formats are exact: channel order, numeric encoding, color space, transfer
function, alpha interpretation, subsampling and memory layout are part of the
format. A driver that cannot implement the exact conversion or scanout path
rejects the operation. There is no lossy implicit conversion for protected or
scanout content.

## 20. Multiplane and compressed images

Each plane has independent layout metadata and a common object lifetime.
Plane-local IDs do not authorize access to other planes. Compression metadata
is device-private or family-verified; clients never supply raw compression
tables as commands.

## 21. Presentation deadlines

A presentation request carries a monotonic deadline supplied by the trusted
presentation WorkInterval. Ember passes the same deadline to the driver as a
work-interval deadline; queueing, command encoding, fence signaling and the
driver's completion workers all use that one value. Missing a deadline is a
performance miss, not license to drop, reorder or reuse memory. A frame that
cannot be presented safely before its deadline fails explicitly and follows
the same drain rules as any other failed submission.

A compositor release is distinct from GPU completion. GPU completion passes
ownership to the compositor; only the compositor's completed release makes a
producer resource reusable. A copy into scanout storage releases its sources
only after that copy completes on the GPU.

## 22. Explicit video model

Video encode and decode are explicit session operations. A session names its
codec, profile, level, resolution range, reference-frame capacity, output
format and protectedness. Bitstreams are input buffers; no driver scans
ambient memory for headers or frames. Reference frames, reconstruction
buffers, entropy state and output images are explicit objects with exact
lifetimes. Hardware without a required codec, isolation or protected path
fails session creation.

## 23. NPU and compute accelerators

NPUs and other accelerators use the same context, memory, queue, timeline,
fault and accounting model as GPUs. Their family code identifies the compiler
backend that produced their binaries. Drivers never execute unverified neural
network bytecode, microcode or tensor programs supplied directly by a client.
Batching, firmware scheduling and power management must preserve per-process
memory and timeline isolation.

## 24. Output protection

Protected content requires a protected context, protected memory and a
protected display path negotiated end to end. Output protection such as HDCP
is reported per connector and link state. If protection downgrades, the driver
fails new protected presentation and reports the change; it does not expose
the plaintext or continue silently. Protected memory is never CPU-readable
through an unprotected mapping, compression, swap, capture or debugging path.

## 25. Security invariants

1. No shader compiler in a driver.
2. No unverified executable GPU or accelerator code.
3. No client-controlled kernel handles, physical addresses or host pointers.
4. No silent feature fallback that changes isolation, coherence or precision.
5. No ambient access to another process's memory through SVA, debug capture,
   compression metadata, video reference frames or protected-content paths.
6. Every reset preserves or explicitly fails outstanding timeline ownership.

## 26. Adapter capabilities

Capabilities are exact and immutable for a device epoch: memory kinds, queue
classes, user-mode queue support, SVA, sparse binding, compression, protected
contexts, video engines, scanout formats, counter isolation and paravirtual
profiles. A driver reports lack of a feature rather than emulating it with
weaker security. Ember may emulate API behavior only when the emulation has
identical correctness, isolation and memory-lifetime semantics.

## 27. Driver restart transparency

Where hardware state can be reconstructed exactly, a driver restart may be
transparent. Otherwise contexts fail with loss of device. Neither form may
leak old memory, reuse a stale epoch or complete a fence for work that did not
finish. Clients always receive an explicit reset or loss indication before a
new epoch accepts work.

## 28. Interoperability boundaries

Interop importing or exporting memory and synchronization uses explicit kernel
objects and exact usage metadata. A foreign file descriptor, handle or pointer
is not authority by itself. The importing driver validates format, dimensions,
alignment, usage, memory backing and lifetime before use. There is no whole
API compatibility layer inside the kernel.

## 29. Driver contract

### 29.1 Scope

A GPU-family driver implements contexts, memory, GPU address spaces, command
queues, timelines, fault reporting, performance counters, video or protected
contexts it advertises, firmware management, power management and recovery.
It uses Tarwin section 22 for memory charging, fences, doorbells and scheduling
hints and DeviceKit for slot lifecycle, registry matching and restart.

### 29.2 Required validation

Before publishing work the driver MUST validate, under the appropriate object
and slot lifetimes:

- the authenticated client process and context epoch;
- the local object IDs and usage rights of every source and destination;
- the memory backing, alignment, size, format and disjointness requirements;
- the command's engine class and family opcode set;
- every wait and signal timeline value;
- the deadline and work-interval identity;
- the queue memory and doorbell binding of section 29.4.

Validation happens on private copies. Shared-memory bytes are transport, not
trusted command evidence.

### 29.3 Contexts, memory and address spaces

For each process context the driver owns one or more GPU address spaces. It
allocates system backing as Memory objects, maps it through DmaBuffers, and
validates the exact Memory/DmaBuffer/IOMMU-domain composition before exposing
the range to the device. Device-local objects are registered over the trusted
aperture before use; CPU-visible objects must fit the resizable-BAR window.
The charged process is the kernel accounting owner, not a process ID in a
client request.

Driver-managed translations are created only for admitted objects and are
invalidated before backing reuse. With SVA, the driver requests a kernel PASID
binding for the process page tables and treats device page requests as CPU
faults with the same permissions. Retirement stops new requests, detaches the
PASID, invalidates IOMMU and device translations, drains writes and releases
page tables in that order.

Sparse binding, residency changes, memory export/import and CPU mappings are
atomic with respect to command execution that can observe them. The driver
never scans all contexts to find one object: registry indexes are by the
kernel or context identity needed for the operation.

### 29.4 User-mode queues

A user-mode queue lets an entitled client publish commands without a system
call on the submission fast path. It is a pair of single-producer/single-
consumer fixed-slot rings in charged shared memory: the client produces
submission slots and consumes completion slots; the device or driver consumes
submission slots and produces completion slots. Geometry is negotiated at
context setup and is never read from writable memory.

Each ring has this byte layout, in memory coherent for CPU and device:

| Offset | Content |
|---:|---|
| 0 | `u64` monotonic producer position |
| 64 | `u64` monotonic consumer position |
| 128 | `capacity` fixed-size slots |

Capacity is a power of two from 64 through 65,536. Slot size is 64 or 128
bytes, negotiated per family profile. Positions never wrap; slot index is the
position modulo capacity. The producer copies the complete slot into ring
memory and then publishes the next producer position with release ordering.
The consumer reads the producer position with acquire ordering, copies the
slot into private memory, validates only that copy, and publishes the next
consumer position with release ordering. Valid positions satisfy
`consumer <= producer` and `producer - consumer <= capacity`. A violation is
transport corruption: quarantine the queue and drain it.

Because both endpoints update ring positions, each ring requires bidirectional
device access to its fixed control memory. Payload direction still determines
which endpoint may write command or completion slots, and family validation
must not substitute one direction for the other. A device-local ring must be
registered as CPU-visible device-local memory. The exact allocation, memory object, DMA
mapping, IOMMU domain, direction, byte count, process charge, context, device
and slot epoch validate as one composition before publication. Initial ring
memory is zeroed before either endpoint is published.

Ring notification is outside the ring bytes. After release-publishing a
submission position, the client may write only its granted byte range in a
designated doorbell page. The CPU mapping of that page is write-only,
uncached and never executable; platforms unable to enforce those attributes
refuse the grant. The driver or device raises the bound interrupt only after
release-publishing completion positions. Neither ring performs a kernel call,
allocation or implicit notification.

A full valid submission ring is definite non-submission. A malformed,
corrupt, stale or nonmatching completion is not retried forever; it
quarantines the lane while the exact outstanding resources drain. Queue
teardown stops doorbells, interrupts and device consumption, drains GPU and
CPU access, invalidates mappings, and only then releases or reuses memory.
Drivers without safe user-mode queue support use mediated queues; they do not
substitute a writable shared doorbell or trusted header in client memory.

### 29.5 Timelines, completion and QoS

The driver completes timelines in exact execution order where the hardware
exposes it; otherwise it completes only after the earliest uncertain work is
known complete. Completion handlers inherit the highest waiting QoS through
Tarwin's fence donation and drop the donation when the waiters drain. Queue
work carrying a presentation deadline joins the corresponding work interval,
and CPU time spent by registered driver workers trains that interval's
scheduler estimate.

### 29.6 Fault reporting and counters

Fault reports include the narrowest honest scope, adapter, context where
known, queue where known, fault kind, address class and whether recovery is
possible. They never include another client's command payload or memory.
Performance counters follow section 17 and are reset or isolated when a
context ends so one client cannot read another client's counter state.

## 30. Conformance

An Ember implementation conforms when, on each advertised adapter:

1. memory charging, aliasing, export/import, CPU/GPU mapping and sparse
   binding match sections 7–10 under fault injection;
2. shared events advance only on actual completion and survive export,
   cancellation, reset and device removal;
3. user-mode and mediated queues reject malformed commands, stale epochs,
   aliasing resources, noncanonical positions and wrong doorbells while
   preserving bounded recovery;
4. presentation demonstrates separate GPU completion and compositor release
   against a real deadline;
5. video, NPU and protected paths fail rather than exposing memory or
   executing unverified code when their requirements are absent;
6. scale benchmarks show submission, completion, cancellation, lookup and
   teardown costs do not grow with unrelated objects, history or adapters.

Hosted offscreen rendering is development evidence, not conformance. The
paravirtual-GPU exit requires a Tessera guest using Ember against the actual
`tessera.tvgpu` contract, with pixels or exact output verified by the host
compositor path.

## 31. Versioning

Ember's API and the GPU-family driver contract version together at an OS
release. DeviceKit's twelve-month Driver API window applies to the kernel
mechanisms the driver uses. New profiles are additive and explicitly
negotiated; an implementation must not reinterpret a version-1 command,
completion, queue or entitlement as a later profile.

## 32. Entitlements

The kernel enforces these entitlement names when drivers query the process's
entitlements. A process receives the intersection of its executable's signed
entitlements and its job ceiling.

| Entitlement | Meaning |
| --- | --- |
| `tessera.ember.render` | Create ordinary render contexts and queues |
| `tessera.ember.compute` | Create compute contexts and accelerator queues |
| `tessera.ember.video.decode` | Create video decode sessions |
| `tessera.ember.video.encode` | Create video encode sessions |
| `tessera.ember.protected` | Create protected contexts, protected memory or protected presentation |
| `tessera.ember.low-latency-present` | Create low-latency presentation queues and use their deadline admission |
| `tessera.ember.performance` | Read adapter-wide performance counters or profiling streams |

`tessera.ember.render` is the minimum GUI entitlement and does not include
compute, video, protected content, low-latency presentation or profiling. A
driver MUST deny object creation or queue use when the kernel entitlement
query denies the required class, even if the client already holds local object
IDs or shared-memory mappings.
