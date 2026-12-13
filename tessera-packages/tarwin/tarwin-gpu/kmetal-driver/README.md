# kmetal-driver

The Tarwin side of KMetal's driver contract (Tarwin.md section 22, decision
GP-062), and its backend for the paravirtual GPU. KMetal (`kios/KMetal`) is
the graphics and accelerator API; a hardware family there reaches the kernel
through its `Kernel/Tarwin/` adapter, and these modules are what such an
adapter is written against. Nothing here imports a Kios framework: the
dependency runs from KMetal to this package, never back.

The Tarwin-side rules of the contract are stated in Tarwin.md section 22;
KMetal's API and `MTL4Driver` protocols are stated in `kios/KMetal`.

## What is here

- `TarwinKMetal`: contexts and epochs (Tarwin.md section 22.6), textures
  with exact format, layout, compression and usage metadata. Destroying a
  texture closes its client reference at once, so it admits no new work,
  while its memory and table slot drain behind GPU uses, CPU mappings and
  compositor sampling before reuse (sections 22.6 and 22.7). It also holds
  shared events as timelines that
  advance only on exact completion or failure (section 22.9), serial
  presentation queues with work-interval deadlines and separate GPU
  completion and compositor release (sections 22.8 and 22.9), verified
  device-program admission (sections 22.5, 22.7 and 22.11), pipeline
  admission over those programs (sections 22.5, 22.6 and 22.7), unique
  allocation memory-pressure accounting with alias-shared charging and
  drain-gated retirement (section 22.7), explicit video session admission
  (sections 22.6 and 22.11), accelerator firmware batching with exact
  ownership isolation and power draining (section 22.11), performance
  counters as device resources, ordered logging control, exact-once recovery
  composition, frame capture and program-scoped shader debugging
  (section 22.10).
  API-visible state is validated before anything is encoded (section 22.5).
  The target has no dependencies, allocates nothing after setup and compiles
  for Embedded Swift. It also holds the driver's allocator of a GPU address
  space and the buffers placed in one (section 22.7; see below).
- `TarwinKMetalTvGpu`: the `tessera.tvgpu` family backend. It encodes
  MosaicDisplay version 1 commands over the user-mode queue pair of Tarwin.md
  section 22.8 through the guest driver's transport in `tarwin/drivers/tvgpu`,
  with the profile's exact uncompressed linear BGRA8 source texture admitted
  before publication.
- `tarwin-sharing/` (`TarwinKMetalSharing`): explicit-rights export/import
  composition between Tarwin's GPU sharing registry and KMetal buffer and
  texture tables, including atomic family translation/admission publication.
- `tarwin-debug/` (`TarwinKMetalDebugging`): kernel-authoritative shader-debug
  composition between Tarwin program/context inspection proofs and the KMetal
  shader-debug table.

No KMetal family in `kios/KMetal` uses these modules yet: KMetal has no
`tessera.tvgpu` family, so nothing here has run beneath KMetal's
`MTL4Driver`.

## Evidence

`Tests/TarwinKMetalTests` runs a client of the contract against the
paravirtual GPU's device model with the shared queue pair as the only
connection, and checks the pixels the host compositor path produces. It also
composes Tarwin's fence timeline and device-recovery epochs from
`tarwin/tarwin-gpu`. This is a hosted test: the guest and device sides run in
one process, without a booted Tessera guest, a virtual machine, doorbell MMIO
or interrupts. The conformance guest (`tarwin/conformance/guest`, case
`device.kmetal-paravirtual-gpu`) runs the same path on QEMU.

```sh
nice -n 10 swift test -j 2 --filter TarwinKMetalTests
sh check-embedded.sh
```

## Driver contexts and adapter epochs

`KMetalAdapterEpoch` is the driver-side owner of one adapter's current
device epoch. Its `KMetalAdapterEpochFacts` freeze the exact supported
operation set and family-private capability bits for that epoch: a missing
feature is reported, never emulated with weaker isolation, coherence,
precision or memory lifetime. Ending the epoch admits no new work. Every
enrolled open context is owed exactly one reset or device-loss indication;
escalating reset to loss is a new indication generation, so a client told
the narrower truth is told the wider truth exactly once more. Rebind is
refused until the pending count reaches zero, then installs a strictly newer
epoch and a new enrollment generation without scanning the contexts of the
old one. Removal never rebinds.

`KMetalContextTable` is the fixed-slot driver-side context registry beneath
that epoch owner (Tarwin.md sections 22.5 and 22.6). Creation composes one
authenticated process, the live adapter epoch, required family features and
the operation classes admitted by the kernel's current executable/job
entitlement intersection. Because this target is family-independent it does
not know Tarwin's process or job types: `entitledOperations` is the driver
service's fresh kernel proof for the exact process at the instant of the
call, never a client mask or a creation-time cache. Every resolution repeats
the epoch, process, operation and entitlement composition and returns a
`KMetalContext` narrowed to the operations still entitled, so tightening a
job ceiling cannot authorize more object creation through a copied proof.
`beginUse`/`endUse` count exact object, translation, execution and scanout
uses. Closing ends admission immediately while the slot remains drain-gated
behind those uses and positive caller evidence. Create, resolve, indication,
close and use counting are direct-index generation operations whose cost is
independent of unrelated contexts. Tests: `KMetalContextTableTests`; scale
evidence: `KMetalContextTableScaleBenchmarkTests`.

## Recovery composition

`KMetalRecoveryCoordinator` composes the family-independent recovery order:
quarantine, exact-once execution failure, GPU/CPU/scanout drains, indication
and rebind. It enrolls live executions by ticket and chains them by family
context and engine indices, so failure costs in proportion to affected live
work and never scans retired history. `KMetalAdapterRecoveryComposition`
joins engine and device recovery to the adapter epoch owner: admission into
the old epoch ends before recovery evidence can be published, reset is
widened to loss as a fresh indication generation, and rebind installs only a
strictly newer epoch after every indication and drain obligation is gone.

`KMetalExecutionRecoveryComposition` joins execution admission to that
tracking. The execution engine calls the recovery-enrollment hook after all
validation, object pins and lifetime references succeed but before the ticket
becomes visible; recovery-storage exhaustion or admission into a quarantined
scope therefore refuses the submission as a whole and rolls the unpublished
admission back exactly, never returning untracked work or manufacturing a
reset failure. The same composition pairs drained engine retirement with
recovery unregistration and routes real engine reset failure into the
coordinator's exact terminal/pending verdicts.

`KMetalContextRecoveryComposition` is the corresponding hardware-context
recovery. It quarantines exactly the affected driver context in
`KMetalContextTable` while the adapter epoch remains live for every other
client; that slot never resolves for fresh work again, even after recovery
finishes, because replacement hardware context state is represented by a
fresh driver context. The still-open client receives exactly one reset
indication before rebind, while closing the reference first withdraws the
obligation. If containment cannot hold one context, escalation ends the
adapter epoch in the same serialized composition and every open client is
owed the wider reset or loss truth. Tests: `KMetalRecoveryTests`; scale
evidence: `KMetalRecoveryScaleBenchmarkTests`.

## Command buffers

`KMetalCommandBuffer` is the command buffer of Tarwin.md sections 22.5, 22.6
and 22.8 over the buffers of one driver-managed address space. Encoding
validates API-visible state before anything is recorded — the live context
and the operation class of each command, every range against the buffer
table with the device access the command needs, a copy's disjointness under
one binding, and a dispatch's compute pipeline — and records the validated
private copy (binding, GPU address, exact bytes, frozen pipeline facts and
exact thread space) into fixed caller-owned storage; nothing executes
because bytes were written. A command buffer itself needs only a live
context: blit encoding checks the render class and compute dispatch checks
the compute class, so a compute-only context carries no render authority.
Barriers record execution and memory-ordering evidence without naming a
memory object: encoding requires a live context carrying either the render
or compute class, refuses an empty stage mask on either side or visibility
outside the contract's bits, and freezes the exact after-stage, before-stage
and visibility masks in the private command copy. Stage bits not listed by
the current contract but inside KMetal's exact `all` wildcard are carried
exactly because that wildcard covers future stages; a bit outside even the
wildcard is refused. The family backend owns their hardware meaning.
Committing or finishing a barrier counts no object use, since the work it
orders already carries that validation and lifetime authority.
`commit` is the explicit submission: every named buffer and pipeline is
validated again against the live context and epoch and counts one use per
command that names it, refused whole with nothing counted when one stopped
resolving. The pipeline-aware commit and finish forms are mandatory for a
batch containing a dispatch; the buffer-only forms refuse such a batch
rather than dropping pipeline lifetime accounting. The family executor
publishes the frozen records to its device and answers `finish` when exactly
that work completed or was discarded, ending each use, so a buffer or
pipeline closed in flight releases its memory and addresses only when the
device no longer names them. An uncommitted buffer counts nothing and
`discard` frees its storage. Direct dispatches record both forms of thread
space exactly: a `dispatchThreads` command keeps its exact non-uniform grid
and its rounded-up threadgroup count, while `dispatchThreadgroups` keeps the
whole groups and their multiplied grid; overflow or a zero threadgroup-axis
refuses encoding. Resource binding, family opcode and hardware-limit
validation remain the family backend's command validation, since the
generic pipeline admission deliberately does not interpret family-private
state. Indirect compute dispatch is recorded in both KMetal forms: three
execution-time `UInt32` threadgroup counts with a fixed positive threadgroup
size, or six execution-time `UInt32` values carrying the thread grid and
threadgroup size. Encoding never copies or trusts those argument bytes; it
validates the live context and compute pipeline, then resolves the exact
12- or 24-byte device-read range either as buffer plus offset or as a GPU
address inside one admitted buffer of the context's address space. The first
GPU address must be 4-byte aligned. Commit revalidates the pipeline and the
arguments buffer and counts both, so neither the program memory nor the
arguments memory can be reused while the device may still read the command;
the pipeline-aware commit and finish forms are mandatory exactly as they are
for a direct dispatch. Draws are recorded in both direct and indexed forms:
`drawPrimitives` keeps the exact primitive topology, vertex start and count,
instance count and base instance, with a zero vertex or instance count an
empty draw recorded exactly rather than refused or dropped;
`drawIndexedPrimitives` additionally resolves the exact index byte count —
the count times the 16- or 32-bit index width, overflow refusing the command —
as a device-read range of one buffer of the same context at a naturally
aligned offset, carries the signed base vertex exactly, and reads no index
memory at all for a zero index count. Encoding validates the live context,
the render operation class and the render pipeline of the same context, and
freezes the pipeline facts; commit revalidates the pipeline and the index
memory and counts both, so neither the program memory nor the index memory
can be reused while the device may still read the command. The pipeline-aware
commit and finish forms are mandatory for a batch containing a draw exactly
as they are for one containing a dispatch. Indirect draws are recorded in
both KMetal forms: four execution-time `UInt32` values for vertex count,
instance count, vertex start and base instance, or five for index count,
instance count, first index, signed base vertex and base instance. Encoding
never copies or trusts those argument bytes; it validates the live context
and render pipeline, then resolves the exact 16- or 20-byte device-read
range either as buffer plus offset or as a GPU address inside one admitted
buffer of the context's address space. The first GPU address must be 4-byte
aligned. An indirect indexed draw also resolves the whole declared index
extent as device-read memory, naturally aligned to the 16- or 32-bit index
width; how much of that extent the device reads remains execution-time data.
Commit revalidates the pipeline, the index memory and the arguments memory
and counts each, so none can be reused while the device may still read the
command. Vertex buffer bindings, render targets, family state and
hardware-limit validation remain the family backend's command validation,
since the generic pipeline admission deliberately does not interpret
family-private state. `KMetalDrawTests` checks exact direct, indexed and
indirect draw geometry, frozen pipeline evidence, object and GPU-address
memory resolution, lifetime drain of pipeline, index and indirect-arguments
memory, and every refusal. `KMetalCaptureTests` checks that an indirect
draw's private copy is captured exactly as submitted.
Mesh draws are recorded in KMetal's direct and indirect forms. A direct mesh
draw preserves whether its grid was expressed in whole threadgroups or in
threads, the exact three-dimensional grid, and both the object and mesh
threadgroup sizes. Both threadgroup sizes are positive on every axis even
when one family pipeline has no object work; a zero grid axis is valid empty
work and is recorded exactly. A thread-expressed grid is not divided at
encoding because execution divides it by the object threadgroup size when the
pipeline has object work and by the mesh threadgroup size otherwise. An
indirect mesh draw names three execution-time unsigned 32-bit threadgroup
counts in a naturally aligned 12-byte device-read range, either as buffer
plus offset or as a GPU address resolving inside one admitted buffer of the
context's address space; those bytes are neither copied nor trusted at
encoding. Encoding validates the live context, render operation class and
mesh render pipeline of the same context and freezes pipeline facts. Commit
revalidates the pipeline and indirect arguments memory and counts each, so
neither can be reused while the device may still read the command. Object
payload layout, mesh output limits, resource bindings, render targets,
family state, device-dependent indirect mesh support and hardware-limit
validation remain the family backend's command validation. Execution
classifies both mesh command forms as render work, while capture
reconstructs their private records exactly as submitted.
`KMetalMeshDrawTests` checks exact grids, dimensions, memory resolution,
refusals, capture fidelity, lifetime drain and execution classification.
Texture-to-texture copies are recorded with texel-exact origins and extents.
Encoding validates the live context and render operation class, resolves both
textures of that same context, requires the explicit `blitSource` and
`blitDestination` usage capabilities, requires exact format, compression and
sample-count compatibility, checks both slice and mip-level references and
the whole region against both mip extents, and refuses overlapping texels of
one binding, slice and level. The record freezes both texture admissions and
the exact geometry. Texture-aware commit and finish forms are mandatory for a
batch containing such a copy: commit revalidates the frozen texture facts
against live admission and counts each texture once per command, so memory
cannot leave while the device may still read or write it. Compressed-block
alignment, layout constraints and hardware limits remain the family backend's
validation because those facts are family-private. A protected source never
copies into an unprotected texture destination.
Buffer/texture copies are recorded in both directions. The caller names the
exact payload bytes of one row in the texture's format plus the row and image
strides of the linear layout; encoding rejects zero, overlapping or
unrepresentable stride arithmetic and derives the exact byte extent itself,
so no client-supplied byte count can carry the command beyond what the layout
describes. That extent must resolve as device-read memory for a
buffer-to-texture copy or device-write memory for a texture-to-buffer copy,
while the texture must carry the opposite explicit blit usage and the texel
region must fit its slice and mip level. One shared binding is a refusal
because linear and tiled views of the same memory cannot be proven disjoint
by their addresses. Protected texture memory never copies back into ordinary
linear memory here: the buffer table carries no protected-memory evidence,
and readback through ordinary memory would expose plaintext. Format density,
compressed-block alignment and family tiling remain the family backend's
validation. Commit and finish account for both the texture and the exact
buffer range before memory can leave.
Mipmap generation is recorded as one validated texture command over every
slice and lower level of the texture. Encoding requires the same live context
and render operation class, resolves the texture again, and requires both
`blitSource` and `blitDestination` because each level is read to write the
next one. A one-level texture records KMetal's exact no-op; a multisample
texture with a mip chain is refused because sample resolution is not a
generic scaled copy. The record freezes the exact dimensions, layer and mip
counts, format, layout, compression token and usage. Filtering precision,
format and compression support, and the device/host execution choice remain
the family backend's execution concern. Texture-aware commit revalidates the
frozen facts and holds the texture until exactly that batch finishes, so a
closed texture's memory cannot leave while the device may still name it.
`invokeAccelerator` is the explicit non-thread-grid accelerator invocation
command for GPUs, NPUs and other tensor accelerators (Tarwin.md sections
22.5, 22.6, 22.7, 22.8 and 22.11 rule 2). It uses the same verified compute
pipeline admission as a dispatch while encoding validates a family-private
invocation-descriptor range as device-read memory, direct inputs as
device-read memory, direct outputs as device-write memory and optional
scratch as device-read/write memory of the same live context and epoch. It
rejects writable overlap under one binding: outputs are pairwise disjoint,
outputs overlap no input or descriptor, and scratch overlaps none of them.
The descriptor bytes, tensor shapes, operator semantics, indirect descriptor
arrays and hardware limits remain family validation of the private command
copy; the generic command freezes program, object, direction, writable
disjointness, context and epoch evidence. Commit counts every direct tensor
range and the pipeline, so closing any object in flight drains behind exact
completion and closing one before submission refuses the batch whole.
`KMetalCommandBufferTests` runs the recorded blit commands through a memory
executor keyed by GPU address and checks the bytes, the refusals and the
drain, plus flat encode/commit/finish cost over thousands of retired
batches. `KMetalBarrierCommandTests` checks exact frozen ordering and
visibility evidence, no-object commit and finish, and the epoch, context,
operation-class and malformed-mask refusals. `KMetalTextureCopyTests`
checks exact private texture evidence, usage and geometry refusals, overlap
rejection, texture lifetime drain, refusal of texture-unaware submission
and exact capture evidence.
`KMetalTextureBufferCopyTests` checks both copy directions, exact linear
extent arithmetic, usage and access refusals, aliasing, protection
boundaries, object lifetime drain and capture evidence.
`KMetalMipmapGenerationTests` checks frozen texture evidence, usage and
multisample refusals, the one-level no-op, drain-gated lifetime, exact
capture evidence and flat lifecycle cost over thousands of retired batches.
`KMetalAcceleratorInvocationTests` checks exact frozen invocation evidence,
memory-direction and overlap refusals, drain-gated tensor and pipeline
lifetime, whole-batch refusal after pre-commit close and flat lifecycle cost
over thousands of retired batches. `KMetalComputeDispatchTests` checks exact direct and indirect
dispatch geometry, frozen pipeline evidence, GPU-address resolution,
pipeline-aware lifetime drain of both pipeline and indirect arguments
memory, and flat dispatch cost. `KMetalIndirectDrawScaleBenchmarkTests`
holds indirect-draw encode, commit and finish cost flat over thousands of
retired batches. `KMetalMeshDrawScaleBenchmarkTests` holds the same mesh
command lifecycle cost flat over thousands of retired batches. Run
`nice -n 10 swift test -j 2 --filter "KMetalCommandBuffer|KMetalTextureCopy|KMetalTextureBufferCopy|KMetalMipmapGeneration|KMetalAcceleratorInvocation|KMetalComputeDispatch|KMetalDraw|KMetalMesh|KMetalCapture"`.

## Execution ownership composition

`KMetalExecutionLane` is the serialized family composition boundary between
`KMetalExecutionEngine` and the pinned noncopyable command buffers whose
records the engine publishes. Its caller-owned association storage is direct
index storage parallel to the engine's fixed submission slots, so admission,
publication, terminal finish and retirement never scan retired history and
never allocate. A family submits only through the lane: admission records the
exact buffer pointer under the same slot the successful engine admission will
use, while an admission refusal leaves the already committed buffer with the
caller because ownership never began. Timeline object lifetime is equally
exact: admission may pin each resolved timeline through `beginTimelineUse`,
a refusal rolls back every pin already taken, and retirement ends each pin
through `endTimelineUse` only after terminal ownership, the execution lease
and positive drain evidence. A pin therefore never leaks behind a rejected
monotonic signal and never ends before the operation storage that names it
is gone.

Publication supplies both `KMetalExecutionPublication` and the exact pinned
buffer admitted for that generation ticket, allowing the family encoder to
use the frozen private command records without resolving client-visible
process, context or ticket numbers. Completion, reset drain and power loss
share one terminal order: end the engine's exact execution lease first,
finish the buffer through the complete object-aware form second, then deliver
the execution's timeline signals and publish its terminal event in their
engine order. Signal and event evidence therefore never runs ahead of buffer,
texture, pipeline, video-session or video-object use accounting. Power loss
journals the engine's terminal events and signals in fixed storage and
publishes them in the engine's active-then-formed ownership order; the signal
journal has one cell for every fixed timeline-operation slot because one
power-loss drain can terminalize every live submission.
Retirement is refused before that finish, and the lane clears its association
only after the engine's drain proof succeeds, so an execution slot cannot be
reused while object memory is still held by the work. A mismatch between
engine ownership and lane association is a composition fault: the lane does
not publish device work or terminal evidence that would falsely claim drained
object lifetime, and the driver must reconstruct or tear down that lane
rather than admit further work. Tests: `KMetalExecutionLaneTests`; scale
evidence: `KMetalExecutionLaneScaleBenchmarkTests` holds submit, publication,
object-aware finish and retirement cost flat over thousands of retired
execution generations.

## Memory pressure

`KMetalMemoryAccountant` is the driver-side adapter memory ledger of
Tarwin.md section 22.7 rules 1 and 2. Admission requires a trusted proof
that the kernel process-footprint charge already succeeded; the proof names
the unique allocation payload, charged process, exact adapter and device
epoch, backing class, byte count and nonzero kernel charge evidence. The
same unique allocation cannot be published twice under another object name.
System, device-local and firmware-resident bytes are accounted separately,
while protected memory is an exact subset reported in addition to its
backing class. Trusted immutable adapter capacities may bound each backing;
nil means the adapter has no separate ceiling, never that memory is hidden
from the report.

Aliases are generation-ticketed object lifetimes and never charge the bytes
again, so export/import or several views of one payload keep exactly one
allocation in the pressure total. External references — CPU mappings, GPU
and DMA translations, scanout, execution, firmware and compositor use — are
also exact generation tickets. Capture, debugging, compression and swap uses of protected
memory are refused by form; CPU mappings, scanout and compositor sampling
of protected memory require positive protected-path evidence, and
unprotected memory cannot claim such a path. Retirement closes an
allocation to new references immediately, but its bytes remain in every
pressure snapshot until aliases and uses drain and the kernel charge release
positively succeeds. `snapshot()` is constant time because every total is
maintained incrementally, so pressure reporting does not scan live objects
or retired history. `KMetalMemoryPressureTests` covers unique charging,
capacity refusal, protected exposure, exact drain and generation reuse; its
scale benchmark repeats the full lifecycle beside 2,048 live allocations
over tens of thousands of retired generations. Run
`nice -n 10 swift test -j 2 --filter KMetalMemoryPressure`.

## Capture

`KMetalCaptureTable` is the frame-capture boundary of Tarwin.md section
22.10 rules 4 and 5. A session is bound at `begin` to one live context's
exact process, context and epoch, and one session is live at a time, as a
capture manager serializes capture on the device; `begin` refuses while one
is, so a later capture never overwrites evidence an earlier one still
serves. Recording copies the validated private command copies of a
committed, unfinished batch — GPU addresses, bindings, exact dispatch
geometry and frozen pipeline facts — into fixed caller-owned record storage
in exact submission order, batch ordinal and command index included; an
uncommitted or finished batch and work of any other context, process or
epoch are definite refusals, so a capture never discloses another process's
command payload or memory. Payload bytes enter only through
`recordPayload`: the range must resolve as device-read memory of the
capturing context itself, the byte count must be the range's exact extent,
and the composition must evidence the memory is not protected, since
protected memory leaves through no capture path. The fixed record and byte
storage is never half written: the first saturation marks the capture an
honest prefix in `saturated` and refuses. When the context's epoch ends,
recording stops and what was captured stays readable until `end`, which
releases the whole session and its storage. `KMetalCaptureTests` checks
exact command and payload recording, every refusal, the one-at-a-time rule,
saturation honesty and epoch-end behaviour. Run
`nice -n 10 swift test -j 2 --filter KMetalCapture`.

## Shader debugging

`KMetalShaderDebugTable` is the program-scoped shader-debug boundary of
Tarwin.md section 22.10 rule 4. A session opens only for a live verified
program whose binary was built with debug information, in a live context of
the adapter, and only when the driver supplies current inspection authority
for the authenticated process or tool. That authority is rechecked on every
state read and breakpoint operation, so a copied session ticket is identity
rather than continuing authority after a grant or job ceiling tightens. At
most one session attaches to a program generation.

The surface deliberately has no GPU-memory read or write operation: debug
state is an ordinal family interface and a breakpoint is an aligned
instruction offset inside the frozen verified program bytes, never an
address, buffer range or arbitrary byte extent. Opening holds one program
use, so closing the client program reference cannot reuse bytes the device
still debugs. Breakpoint capacity is the trusted hardware capacity of that
one program; duplicate, misaligned, out-of-program or excess breakpoints
are refused before the device is touched, and a failed removal remains
recorded rather than being rewritten as removal. A fixed program-to-session map makes
the at-most-one-session rule a direct lookup without restricting scarce
hardware sessions to low-numbered program slots. Closing or a context epoch
end detaches the device before the program use ends. If detach evidence is
not positive, the generation stays occupied but inactive: it accepts no
operation and is never reused with uncertain breakpoints, watchpoints or
halted execution state.

The kernel-authoritative composition lives in the separate `tarwin-debug`
package: `KMetalKernelShaderDebugging` compares the kernel context and
program proofs with the frozen driver resolution: digest, byte count,
operation class, engine and debug-information bit. It then uses the kernel program registry's live inspection-proof resolution
and evaluates `GpuInspection.debugAdmits` again before every open, state
read and breakpoint mutation. Revoked inspection authority therefore cannot reuse an
open session, while close and epoch-end teardown remain authority-free so a
revoked debugger cannot strand device debug state. Tests:
`KMetalShaderDebugTests` and `TarwinKMetalDebuggingTests`; scale evidence:
`KMetalShaderDebugScaleBenchmarkTests` and
`TarwinKMetalDebuggingScaleBenchmarkTests` (run the latter with
`--filter TarwinKMetalDebugging` in `tarwin-debug/`).

## Verified programs

`KMetalProgramTable` is the driver-side admission boundary for device
programs on GPUs, NPUs and other accelerators (Tarwin.md sections 22.5,
22.6, 22.7 and 22.11). Source text, intermediate code and unverified
machine code are refused by form. A program exists only when the verified
module record carries a nonzero verifier identity and digest, matches the
adapter's exact family, revision and one supported engine, the live context
holds exactly the render or exactly the compute class, and the evidence's
byte count resolves as an executable, device-readable extent of a buffer of
that same context. Admission holds that buffer's memory until the program is
released, so closing the buffer cannot reuse memory the program still names.
Every use resolves the generation ticket again against the live context and
epoch. Closing a program ends the client reference at once while its slot and
evidence drain behind submitted execution uses and the family/platform's
device-translation evidence, so a stale or reused generation cannot admit new
work and physical memory cannot be reused while the device may still fetch
the binary. The table records admission only; verification, compilation and
pipeline or dispatch construction remain the loader and family backend's
work. Tests: `KMetalProgramTests`; scale evidence:
`KMetalProgramScaleBenchmarkTests`.

## Pipelines

`KMetalPipelineTable` is the driver-side admission boundary for pipelines
(Tarwin.md sections 22.5, 22.6 and 22.7). A pipeline exists only as
validated programs of the same live context plus the nonzero family-private
token of its validated immutable state; the driver holds no compiler, so
construction, linking and fixed-function validation remain the loader and
family backend's work. A compute pipeline binds exactly one admitted
compute program; a mesh render pipeline binds up to three admitted render
programs for its object, mesh and fragment stages; a classic render
pipeline binds up to four admitted render programs. Mesh and classic render
pipelines are different kinds even though both carry the render operation
class, so primitive drawing cannot name a mesh pipeline and mesh drawing
cannot name a classic render pipeline. The family backend still owns
stage-role validation because the generic program evidence does not
interpret shader-stage roles. Every constituent program must carry the
operation class of the pipeline's kind, which the context must hold, and
every one must have been
admitted for the same single engine. Admission holds each program for the
pipeline's whole life, so closing the client's program reference cannot
release memory the pipeline still executes, and the stage facts the
pipeline captured — binary extent, digest and debug-information fact —
stay exact however the client's references change. A refusal holds nothing:
programs already counted are released before the failure answers. Every
use resolves the generation ticket again against the live context and
epoch. Closing ends the client reference at once while the slot and its
program holds drain behind submitted uses and the family/platform's
evidence that the device translation of the pipeline state is gone, so a
stale or reused generation cannot admit new work and program memory is not
reused while the device may still fetch it. Tests: `KMetalPipelineTests`;
scale evidence: `KMetalPipelineScaleBenchmarkTests`.

## Accelerator firmware batching

`KMetalAcceleratorScheduler` is the family-driver batching boundary for GPU
compute, NPUs and other accelerators (Tarwin.md section 22.11 rule 2). It
pairs the execution engine's validated `KMetalExecutionPublication` with the
verified-program table's `KMetalProgramDescription`; neither a firmware
message nor shared-memory bytes create ownership. A work pair is admitted only
for one operation class, one engine, the scheduler's exact adapter and device
epoch, and the process's current entitlement answer. Firmware batching of
mixed process/context ownership requires positive concurrent-work isolation
evidence. Without that evidence a batch remains single-ownership even when
the hardware could physically run the lanes together.

Queue numbers remain local object identities. The scheduler keeps ordering by
the exact queue generation and context, permits at most one lane of a serial
queue in a batch, refuses queue-serial regression while earlier work is live,
and executes batches in formation order so firmware concurrency cannot
overtake one queue. Completion evidence names exact process, context, queue
and serial; unknown, duplicate or cross-owner evidence faults the batch rather
than being retried or coalesced. Terminal events carry the validated
publication and frozen program digest back exactly once. Reset draining,
managed suspend/resume and terminal power loss distinguish `.reset`,
`.faulted` and `.powerLost` while preserving positive completion evidence.
Live execution can enter suspension only when trusted family capability and
current firmware evidence both prove exact preservation; power removal has
no execution context to resume, so `.off` first requires drain or explicit
failure. In-place retry is never invented. Admission, completion, ordering and
retirement use fixed caller-owned direct-index/open-addressed storage rather
than scans over retired history. Tests: `KMetalAcceleratorTests` and
`KMetalAcceleratorScaleBenchmarkTests`.

## Video sessions

`KMetalVideoSessionTable` is the driver-side admission boundary for explicit
video sessions (Tarwin.md sections 22.6 and 22.11). A session names decode
or encode and an immutable descriptor: exact family codec, profile, level
and output-format identifiers, a resolution range, a reference-frame
capacity and its protectedness. Creation succeeds only when trusted family
hardware evidence exactly admits that shape — the resolution range inside
the hardware's, the reference capacity no more than the hardware's — and
the hardware reports session isolation, plus a protected path for a
protected session; hardware without the codec, isolation or protected path
fails creation rather than emulating it with weaker memory lifetime. The
live context must hold the matching video operation class, and the
protected class for a protected session. `validate(texture:in:…)` admits an
object into a session's command only when the texture resolves in the
session's own live context, carries the video-reference usage and sits on
the correct side of the protected boundary — protected memory never enters
an unprotected session and a protected session never uses unprotected
memory. Bitstreams are input buffers of explicit commands; the table never
scans memory for headers or frames, and bitstream parsing, reference,
reconstruction, entropy and output roles remain the family's command
validation. Every use resolves the generation ticket again against the live
context and epoch. Closing ends the client reference at once while the slot
drains behind submitted uses and the family's evidence that reference
frames, reconstruction buffers, entropy state and firmware execution
references are gone, so session memory is not reused while the device may
still read it. Tests: `KMetalVideoSessionTests`; scale evidence:
`KMetalVideoSessionScaleBenchmarkTests`.

Sessions do their work through the command buffer's explicit video commands
(Tarwin.md section 22.11 rule 1). `decodeVideo` and `encodeVideo` resolve
the session again against the live context and epoch, require the session's
own operation class in the context's current entitlement word before any
session fact is read, and validate every explicit object of the operation:
the bitstream is an exact device-read (decode) or device-write (encode)
range of one buffer of the same context, disjoint from the binding of the
output and of every reference frame; the output image resolves in the same
context with exact video-reference usage, the session's output format,
dimensions inside the session's resolution range and memory on the
session's side of the protected boundary; each reference frame resolves
with video-reference usage on the same side, never the output image itself,
and their count exceeds neither the session's admitted reference capacity
nor the record's limit of sixteen, the most one frame's reference picture
lists of the codecs this contract serves can name. The record freezes the
session shape, the bitstream range and the texture facts, so execution
never depends on a client reference that may close in flight; bitstream
contents, headers, reference-list construction, reconstruction and entropy
state are execution-time data and the family backend's validation, never
copied or trusted at encode time. A batch containing video work commits and
finishes only through the session-aware forms — every other commit and
finish refuses it — which revalidate the session's exact frozen shape
against live admission and count the session beside the bitstream and every
texture, so a session closed in flight drains behind the device exactly as
its objects do. Tests: `KMetalVideoCommandTests`.

## Performance counters

`KMetalCounterTable` is the performance counters of one adapter (Tarwin.md
section 22.10 rule 3). A counter is a device resource: the driver registers
each hardware counter once with its scope and the exact hardware fact of
per-context attribution isolation (`KMetalCounterDevice` is the family's
read and reset access), and at most one context holds it at a time. Opening
validates the driver's proofs, never the client's request: any open needs a
live freshly resolved context carrying the `performance` operation class,
which it has only when the kernel's entitlement query admitted
`tessera.kmetal.performance`; a context-scoped counter opens only when the
hardware isolates attribution, since an unisolated one would report other
clients' work; an adapter-wide counter opens only with the driver's proof of the broader profiling
authority (the system-wide profiling authority of section 28), because it
can reveal every client's activity. Every read repeats the current
performance-operation check, and an adapter-wide read repeats the broader
authority proof rather than treating the open as continuing authority. The
table keeps no values — the device is the counter — and when a context's
epoch ends every counter it held is reset through the device and the hold dies with the epoch, so no client
reads counter state another client's work produced; a counter the device
does not reset is unregistered rather than reused with uncertain state;
only a later explicit registration with fresh trusted hardware evidence can
bring that family counter back. Family counter numbers resolve through
caller-owned open-addressed index storage whose entries are never deleted,
so reset failures do not accumulate tombstones across history. `open`,
`read` and `close` are an indexed lookup plus a generation; ending a
context walks the table once, bounded by the hardware counters that exist.
Registration uses the same index and a constant-time free list rather than
scanning existing counters.

The package decision the rule leaves open: the broader profiling authority
reaches the table as the `adapterWideAuthority` proof bit of `open` and of
every adapter-wide `read`, which the driver answers from its own kernel
query, because the seven GPU operation entitlements of section 25.4 name no
adapter-wide class and the operation word a context carries is exactly those seven. Tests:
`KMetalCounterTests`; scale evidence: `KMetalCounterScaleBenchmarkTests`
repeats open/read/close beside 1,024 registrations after thousands of
failed resets and explicit re-registrations.

## Logging control

`KMetalLogControl` is the driver logging rule engine of Tarwin.md section
22.10 rule 4. A compile-time log point names exact numeric subsystem and
category IDs plus one exact level; levels are not thresholds. Ordered rules
match the whole triple, the first live rule wins, a rule removal leaves a
hole rather than reordering later rules, and no match disables the point.
Rule changes resolve every registered point once into a parallel
caller-owned decision byte, so the steady-state disabled check is that one
byte's comparison before formatting, message evaluation, allocation, IPC or
a lock; it never scans the rule list. Enabled points admit every event.
Sampled points use Tarwin's deterministic one-in-sixty-four policy, with the
first occurrence admitted and the sequence restarted by a control change.
The control stores no message, command payload, pixels, backing memory or
process-private bytes; platform publication ordering and redacted emission
remain the driver service's composition obligations. Tests:
`KMetalLogTests`; scale evidence: `KMetalLogScaleBenchmarkTests`.

## User-mode queue rings

`KMetalUserRing` is the section 22.8 rules 3 to 7 transport every family
backend's user-mode queue is a pair of: one single-producer/single-consumer
fixed-slot ring endpoint in charged memory shared with exactly one peer.
The layout is the section's own — the monotonic producer position at byte 0,
the consumer position cache-line separated at byte 64, fixed-size slots from
byte 128 — over the negotiated geometry the driver carries as trusted state
(capacity a power of two from 64 through 65,536, slots of exactly 64 or 128
bytes), never parsed from writable ring memory. Publication copies the
complete slot and then release-publishes the next position; consumption
acquires the peer position, copies the slot into private memory — the only
bytes validation may trust — and release-publishes consumption. Positions
never wrap; a producer position that cannot advance is corruption, never a
silent wrap. Each endpoint holds private high-water state beside the
canonical `consumer <= producer`, `producer - consumer <= capacity` window:
the peer position may batch forward but never regresses, and the endpoint's
own word must remain exactly its last publication, so a faulty or hostile
peer rewriting shared control memory is transport corruption rather than a
ring state. Corruption latches in the endpoint (`isViolated`) because no
later rewrite can restore the lost ordering evidence; the lane owner
quarantines the queue and drains its exact outstanding resources, and a
full valid ring answers `full` — definite non-submission — distinct from
corruption so legitimate backpressure is never quarantined. The type
allocates nothing, performs no kernel call and no notification: the
doorbell write after a submission publication and the interrupt after a
completion publication are the lane owner's granted doorbell range and
bound interrupt, outside the ring bytes (rule 6). `initialize` zeroes the
ring before either endpoint is published so no prior-generation byte
becomes queue evidence; `opening` refuses memory whose positions are not
canonically ordered. Caller memory overlapping any control word or slot is
refused as malformed, so a peer-controlled alias cannot mutate queue
evidence while it is copied. Tests: `KMetalUserRingTests`.

`KMetalUserQueueClient` and `KMetalUserQueueDevice` compose the two endpoint
pairs into one serialized lane. The client half raises its doorbell hook only
after a command position is release-published; a full valid command ring is
definite non-submission and raises no edge. The device half consumes a
command only when one fixed completion-ownership record can carry its exact
terminal evidence: completion bytes are copied into private storage before
publication, full completion-ring space is honest retained backpressure in
FIFO evidence order, and the interrupt hook runs only after at least one
completion position is published. Active commands, retained completions and
reset/quarantine drain leases are generation-tagged exactly-once ownership
records. Live work completes normally; a non-live lane can transfer accepted
commands and retained receipts for drain. `takeUnconsumedCommandForDrain`
closes the remaining ownership gap for a valid command still published in
the command ring when the lane stops: after older active and retained
ownership has drained, the ring consumer position advances exactly once,
the private command copy moves under a drain token, and positive transport
drain is impossible until that lease finishes. Ordinary `quarantine()` is
conservative and treats shared ring bytes as no longer proving publication;
`quarantinePreservingCommandRingEvidence()` is the narrower conviction
for an external fault such as doorbell misuse while the endpoint's transport
evidence remains intact, and it is what permits seizure. Corruption observed
during seizure latches transport loss rather than inventing ownership from
bytes a peer may rewrite. Tests: `KMetalUserQueueLaneTests` and
`KMetalUserQueueLaneScaleBenchmarkTests`.

## Queue timeline waits and signals

A presentation queue is serial, and Tarwin.md section 22.9 rule 1 lets a
queue wait for or signal a timeline value in that order. `wait(on:context:)`
and `signal(_:context:)` record such operations against a timeline identity
the driver has already resolved against the authenticated context's own
objects — never a client-supplied number trusted by itself (section 22.5
rule 3). Recording moves nothing: a frame presented while operations ordered
before it have not executed is submitted to the queue exactly as a published
one is — timeline point reserved, source retained — but the device never
sees it; its serial is zero until publication because completion evidence
can never match first. A backend acceptance or completion carrying serial
zero is therefore not evidence at all: it is corrupt transport and loses the
queue just as an explicit device fault does. `service(now:textures:reached:signal:)` runs the ordering machine:
the driver answers each wait from its own resolution of the timeline (a
coherent fence word or another event of the driver, never client bytes),
each signal whose turn has come is delivered exactly once in submission
order, and a frame whose preceding operations have all passed is published
then, reported as `deferredPublication` with the serial completion evidence
now matches. Publication uses the service call's current monotonic time, not
the stale instant at which the client first queued the frame. If that time
has reached the frame's deadline, the device never sees the frame: its
timeline point fails, its never-submitted source is released, the queue
reports `deadlineMissed`, and the ordered timeline operations remain
ordered rather than being dropped or reordered (section 22.9 rule 4). An
operation ordered after the frame in flight executes only once that frame's
GPU completion or failure is known, because completion is what work ordered
before it proving itself is; compositor ownership is past completion. A full
ring at deferred publication is definite non-submission (section 22.8 rule 7)
and is retried at the next service until the deadline rule fails the frame,
while a transport fault fails the frame's point exactly as a synchronous
fault does. The
operation storage is fixed at sixteen slots per queue, bounded exactly like
the ring geometry, and a full store refuses recording with nothing ordered.
Queue loss discards the operations with the queue and fails the waiting
frame's point, so no waiter on the queue's own timeline is left
indeterminate (section 22.9 rule 3). When those identities are destructible
shared-event objects, recording pins each object exactly once; the pin ends
when the operation passes or when queue loss drops it, never in both, and a
pin refusal records nothing. Tests: `KMetalTimelineOperationTests`.

`KMetalDriverEventTable` is the fixed-storage object table behind those
timeline identities (Tarwin.md sections 22.2 and 22.9). A shared event starts
at zero and is one monotonically advancing 64-bit value: CPU writes and
device signals at or below the current value are successful no-ops, never
backward motion. Waits compare `current >= target`. Notification registration
is one-shot fixed storage, answers `alreadyReached` without consuming a slot
when the comparison is already true, and is cancelable exactly once so a
timed wait cannot leave a registration that fires after its timeout. Each
event owns its live registrations in admission order, so publishing its
signal visits only listeners of that event rather than unrelated fixed
listener storage. Event and listener tickets are generation tagged; closing
an event stops new queue uses and listeners at once while already admitted
work drains, and reuse is impossible until uses, listeners and
execution-owner references have all positively drained. The execution
engine's and presentation queue's timeline pin callbacks are the
composition boundary for that drain.

`KMetalDriverEventFenceTable` is the fixed parallel export binding that
makes such an event the Tarwin fence of section 22.2. Its slots are parallel
to the event table's, so binding and publication are direct generation-checked
operations. The stored fence value is explicitly copyable: a noncopyable
platform fence is adapted behind a copyable handle-plus-gate value rather than
making fixed export storage depend on move-only destruction behavior. One event
generation has at most one fence: additional client handles are rights-reduced
duplicates of that kernel object, never independent timelines. A repeated bind
of that exact generation remains the duplicate-export answer even after the
event closes and even after positive drain has closed the driver handle:
neither close nor unbinding can manufacture a second timeline for the same
event generation, while a later generation of the same slot binds normally.
Binding pins the event before invoking the composition's factory,
which constructs the driver-owned fence at the event's exact current value;
factory refusal rolls back the pin with no publication. Publication is only
of a value the event has already reached, duplicate or backward publication
is the same successful no-op as the event's monotonic rule, and a fence
refusal is terminal for the binding. One combined signal publishes the fence
after the event value itself and before the first listener notification of
that value, so no listener can observe the driver timeline advanced while
its exported fence still necessarily shows the preceding value. Queue,
device-completion and drain paths may present the opaque timeline identity
directly; it is still resolved as the same generation-tagged ticket, never
trusted as index evidence, for inspection, fence access, publication,
signaling, terminal loss and unbinding alike. Device-slot revocation is
positive terminal loss evidence: after the kernel fence composition has
disconnected that owner and woken the fence's waiters with device loss, the
export binding records the loss without inventing a final event value or
attempting another signal.
Unbinding is positive drain evidence, not client teardown convenience: the
object must be closed, every use except the export pin must be gone, and
the fence must hold the final value or be lost. Only then may the driver's
signaling handle close and the event pin end, whether teardown names the
event value or the opaque identity already carried by drain evidence. Tests:
`KMetalDriverEventTableTests` and
`KMetalDriverEventFenceTableTests`, the event-backed execution test in
`KMetalExecutionTests` and the event-backed presentation tests in
`KMetalTimelineOperationTests`.

## Protected presentation

`KMetalOutputProtection` is the negotiated protection state of the connector
a family backend puts frames on (Tarwin.md section 22.10 rule 5): disconnected,
unprotected, authenticating, or protected at a nonzero ordered level. A
protected texture may be presented only by a live context carrying the
`protected` operation class and only when the backend's current state
completes the required level. The caller states the content's minimum in
`present`; zero means the weakest completed protected negotiation. Passing a
nonzero level for unprotected content is meaningless and is refused rather
than carried silently.

Admission is not only checked once. A protected frame held behind timeline
operations is rechecked immediately before publication. If protection has
weakened, the device never sees its source: the frame's timeline point fails,
the never-submitted texture returns to the client at once, the driver reports
`protectionFailed`, and the serial queue itself stays usable. This is the
smallest honest failure: a connector downgrade is not evidence that the
transport is corrupt. If a downgrade happens after publication, the family
backend must serialize the recheck with the operation that puts the image on
the link and report the frame `.failed(serial:)` when plaintext presentation
can no longer be ruled out; it must never present it silently.

`KMetalExportedPresentation` forwards `sourceRequirement` and
`outputProtection` exactly from its wrapped backend, so exporting a fence
cannot widen the admitted texture profile or invent a protected display path.
Tests: `KMetalPresentationQueueTests` and `KMetalExportedEventTests`.

## Exported shared events

A queue's shared event can be exported as a Tarwin fence (Tarwin.md section 22.9, decision GP-061). Wrap the family backend in `KMetalExportedPresentation(base:fence:value:)` and make the queue with `KMetalPresentationQueue(context:exporting:)`: the event starts at the value the fence holds, and each time it advances, for the completion or the failure of exactly the work that was given that point, the queue calls the backend's `eventAdvanced(to:)` and the wrapper signals the fence. Submitting, a full ring, an empty poll and the compositor's release do not. A fence that refuses a signal is not signaled again (`fenceLost`).

`tarwin-fence/` is the package `TarwinKMetalFence`: `KMetalTarwinFence` makes the fence with `Fence.create` over a word of memory the driver shares with its device, signals it with `Fence.signal`, exports it with reduced rights through `Handle.duplicate`, and closes only the driver-owned handle with `Handle.close`. The close is invalidated exactly after a positive answer: a failed close remains retryable, while exported duplicates can keep the kernel fence object alive without keeping the driver's signaling reference. `KMetalDriverEventExportTableTests` composes the driver event table's export binding with these real fences through the kernel's own fence-call providers: the binding's factory makes the fence at the event's exact current value, one combined signal operation advances the event and publishes the same advancement to the kernel fence, a refused close leaves the binding retryable, and the positive close consumes only the driver's reference while a rights-reduced duplicate keeps the kernel timeline serving waits. Run `nice -n 10 swift test -j 2 --filter KMetalExportedEventTests` here, `--filter 'KMetalTarwinFenceTests|KMetalDriverEventExportTableTests'` in `tarwin-fence/`, and `--filter ExportedEventTests` in `tarwin/tarwin-gpu/gpu-kernel/` for the same queue against the kernel's fence space.

## GPU address spaces and buffers

`KMetalAddressAllocator` is the driver's allocator of one driver-managed GPU address space (Tarwin.md section 22.1 rule 3, decision GP-065): lowest fit over a fixed range and granule, an address reused only after the driver says the old translation is gone, and `holder(of:bytes:)` to find the one live allocation, and the owner it was made for, that holds a whole range. `tarwin-address/` (`TarwinKMetalAddress`) runs it over the range the kernel reserved for the space with `DeviceSlot.reserveAddresses`.

`KMetalBufferTable` is the buffers of one such space (Tarwin.md sections 22.5, 22.6 and 22.7; decision GP-066). A buffer is a linear byte range with the device's access to it (read, write, execute; never write and execute together) and a GPU address from the allocator. A command's range is validated as buffer, offset and length (`range(of:…)`) or as GPU address and length (`range(at:…)`): only a nonempty range inside one open buffer of the asking context's epoch, with access the buffer has, resolves. `close` ends the reference at once and answers `draining` until submitted work that names the buffer completed (`beginUse`/`endUse`), its CPU and DMA mappings drained and its translation left the device and the IOMMU; then the addresses return to the space. On Tarwin, hand the table the allocator with `KMetalTarwinAddressSpace.withAllocator`.

Run `nice -n 10 swift test -j 2 --filter "KMetalBuffer|KMetalAddressAllocator"` here and `--filter KMetalTarwinAddressSpaceTests` in `tarwin-address/`.

## Memory-backed buffers and textures

`GpuKMetalMemoryComposition` in `tarwin-gpu/memory` publishes memory-backed KMetal buffers over an exact object-local extent of the unique charged allocation (Tarwin.md section 22.7). The extent defaults to the whole allocation and may instead name a nonempty subrange inside it. Publication validates the memory lifetime and access composition before taking object-alias and translation references; the family installation callback receives both the chosen GPU translation and the same memory placement, and refusal rolls every reference back. The allocation is charged once however many object extents alias it. Lease retirement resolves the exact allocation of the alias ticket and the allocation and kind of every use ticket before consuming anything.

It also publishes memory-backed KMetal textures (Tarwin.md section 22.7). The family supplies the trusted texture extent after validating format, layout, compression, dimensions, mips, layers and sample count; the composition checks only portable facts: the extent is nonempty, data-only device memory, inside the unique charged allocation, in the same process/adapter/device epoch as the admission, and protected exactly when the charged memory is protected. System-backed publication composes the exact Memory/DmaBuffer/IOMMU proof and holds object-alias, DMA-translation and GPU-translation references; device-local publication composes the registered aperture proof and has no DMA reference. The family installation callback is the atomic boundary for family-private tiled translation and object state: refusal rolls back every memory reference before publication. Ending a texture lease is explicit after texture destruction and drain, validates the use kinds and allocation pairing before consuming any ticket, and never charges the allocation again. Tests: `KMetalMemoryCompositionTests` and `KMetalTextureMemoryCompositionTests` in `tarwin-gpu/memory`.

`GpuKMetalPresentationMemoryQueue` is the same memory composition for the
serial presentation lifecycle. It acquires scanout ownership before a
memory-backed texture frame can be encoded, rolls it back on a definite
pre-publication refusal, transfers it atomically to compositor ownership at
GPU completion and releases it only at the compositor release. A deferred
frame that misses its deadline or loses its protected path before
publication never enters the device, so scanout ownership ends at that
failure; explicit frame failure, uncertain submission failure, epoch loss
or transport loss instead holds the reference until positive retirement
drain evidence. If the exact scanout-to-compositor handoff fails, a later
positive compositor release still consumes the retained scanout reference;
it is the same allocation reference and the release proves sampling has
ended. The composition is a noncopyable fixed-state wrapper:
memory ownership cannot be duplicated, and a generation that stops
resolving exactly closes the lane to new presentation rather than
dropping or double-consuming a reference, while service and exact
retirement remain available to reduce exposure. Object-backed timeline wait
and signal operations keep the underlying queue's exact pin lifetime: a pin
begins only when the operation is admitted and ends once when the operation
passes or queue loss drops it.

## Explicit-rights sharing

`tarwin-sharing/` is the `TarwinKMetalSharing` package. It composes `GpuShareRegistry` with `KMetalBufferTable`, `KMetalTextureTable` and `KMetalMemoryAccountant` without making either core target depend on the other's layer. Export compares the open object, kernel resource proof, charged allocation, memory-accountant ticket, process, context, adapter and epoch before creating an export capability and a no-extra-charge memory alias as one pair, with protectedness preserved exactly rather than narrowed or added. Import uses the imported alias as the object binding and admits the object only after family installation: a buffer's exact GPU address, byte count and device access are installed atomically before publication, while a texture's copied dimensions, format, layout, compression, sample and mip shape are admitted before publication. Every import also begins a memory-accountant alias for the same unique allocation, so export/import duplication never charges bytes twice but does keep the allocation visible in adapter pressure and blocks premature charge retirement. Refusal rolls back the never-visible sharing alias, memory alias and address/table state. Later command validation resolves the open table object and the sharing alias again under the recipient's live executable/job entitlement intersection. Retirement requires the object table to have released the memory plus positive drain evidence, then retires the sharing and memory aliases together; closing a client reference is not memory retirement. Tests: `TarwinKMetalSharingTests`, including exact pressure aliasing, rollback and a flat-cost import/resolve/retire benchmark.

## Sparse resources

`KMetalSparseResidency` is the driver contract's sparse-binding validation
and lifetime state of one sparse resource of one context's epoch (Tarwin.md
section 22.7 rules 4 and 5). The family states the trusted geometry — the
fixed region granularity, the exact region count and the negotiated
unbacked-read behavior — never the client's writable memory. Writes to an
unbacked region always fault; an unbacked read answers the family's zero
value only when zero-fill was negotiated. `bind` validates the live context
and epoch, an unbound region, exact backing of whole regions inside one open
buffer of the same context with the access the binding carries (read, write
or both; never execute, since device programs enter only through the
verified-program admission), and a backing GPU address aligned to the region
granularity. The install and invalidate callbacks are the driver's atomicity
boundary: publication happens only after an atomic device-visible
installation, and a failed installation publishes nothing and holds nothing.
The backing buffer counts one use for the binding's life, so its memory and
GPU addresses cannot be released — nor its physical pages reused — while the
region may still translate to them. Rebinding requires an explicit unbind
first, so an old and a replacement page never mix inside one region while
invalidation is uncertain; a failed invalidation preserves the binding and
its hold. Unbind and drain need no context gate, since teardown and
revocation must always reduce exposure; drain visits live regions only, in
reverse publication order, so its cost does not depend on how many regions
the resource has. Tests: `KMetalSparseTests`; the scale benchmark repeats
bind/unbind pairs over a 4,096-region resource.
