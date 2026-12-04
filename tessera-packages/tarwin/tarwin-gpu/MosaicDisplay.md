# MosaicDisplay 1 — paravirtual presentation on Tarwin

MosaicDisplay is the user-space compositor. It alone configures displays and
the seat's input routing. Tarwin §22 supplies memory attribution, revocable
doorbells, timeline fences and work intervals. DeviceKit supplies an isolated
driver slot. KMetal is the graphics API and Tarwin's GPU driver contract (decision GP-062; "Ember" is the superseded name); the host's Metal is only a hosted rendering backend, not the device contract. The contract's rules above this document's limited paravirtual presentation profile are still stated in [Ember.md](../../tessera/roadmap/Ember.md), and are cited from there.

## Objects and ownership

A display output is a compositor-owned mode and a pool of private backbuffers.
Output configuration, z-order, focus, rotation and mode selection are not app
GPU commands. A mode change, hot unplug or compositor restart retires the old
output generation and its input map. Acquire only an unscanned backbuffer and
never overwrite one still used for scanout. Drivers without hardware support
for the required isolation must refuse the operation.

Mosaic grants one client in one authenticated GPU context access to a surface.
The grant binds the process, authenticated GPU context, compositor, nonzero
context-local surface ID, non-repeating slot epoch, format and dimensions. IDs on the wire are local, not capabilities
or addresses. Charge system or device-local backing and aliases once against
the client job **before** admission; retain and drain mappings before refund.
A destination must be writable and a blit source must be a separately retained
readable image in that context, with disjoint backing, exact size and format.
Do not infer authority from a guessed ID, the numerical process ID in an
untrusted command, or a visible window. All grant resolution occurs under
the kernel/driver registry's lifetime rules.

A VM scanout, or each individual guest window (including Android), has a
separate surface. The compositor can place these alongside native windows; it
does not grant the VM a physical connector, a global input stream, or another
app's pixels. TVMM owns guest-agent mapping and injection. Input is routed
only with a live input grant, to the topmost hit surface in the **latched**
layout in its local pixel coordinates. Revoking a surface/output or changing
focus invalidates pending routing; keyboard input additionally requires the
seat's current focus grant. Clipboard, camera, audio and file-picker grants
are independent and not encoded by this interface.

## Surface profile 1

This first profile is a real, limited presentation contract, not a complete
KMetal API or any host GPU firmware ABI. Negotiate at context setup; no silent
fallback. It uses single-sample linear BGRA8 2D images, no scaling,
1…16384 pixels on each axis, and a single outstanding frame per surface.
A clear fills the destination with one pixel value; a blit copies
the complete 2D image. A hosted Metal provider implements those semantics
with a render pass or blit encoder. The portable software provider implements
them as exact memory fills and copies so every architecture has a reference
backend; neither provider makes queueing itself a completion. Shader delivery stays on the separate
verified module path. Unsupported formats, shader features and opcodes fail,
rather than executing user code or bypassing the TVISA verifier. A guest
binding needs no Apple SDK. A hosted provider may use the Metal SDK.

Submit only on a prebound queue, with monotonic nonzero 64-bit serials (gaps
allowed, never wrap). The trusted presentation WorkInterval supplies a
monotonic deadline and aligns scheduler donation to the driver's workers.
Reject new work for a retired epoch. Queueing or dispatch does **not** signal
the exported Fence; signal only the frame actually completed by the device.
The scheduler and coherent fence word remain Tarwin kernel services.

### Command (64 bytes, little-endian)

| Offset | Width | Field |
|---:|---:|---|
|0|4|ASCII TMS1|
|4, 6|2 each|version 1; opcode 1 clear+present or 2 blit+present|
|8, 16, 24|8 each|slot epoch, serial, surface|
|32|8|local source image for blit; zero for clear|
|40|8|nonzero work-interval deadline|
|48|4|linear BGRA8 (B in low byte), zero for blit|
|52, 56|4 each|exact grant width and height|
|60|4|reserved zero|

### Completion record (32 bytes, little-endian)

ASCII TMC1 at 0; u16 version=1 at 4; u16 phase at 6; u64 epoch, serial and
surface at 8, 16 and 24. No unbound mailbox may supply a completion. On the
user-mode queue transport this record occupies the first 32 bytes of a
64-byte fixed slot; bytes 32…63 of that slot are reserved zero and are
validated before the record is interpreted.

1. Phase 1 (rendered): exact successful GPU completion; ownership passes to
   the compositor, not back to the producer.
2. Phase 2 (released): compositor no longer samples the source; only after
   phase 1, and only once. A copy into private scanout storage releases its
   inputs **after** the copy GPU completes; it does not mean scanout latched.
3. Phase 3 (failed): fail the submission and quarantine retained mappings.
   A provably unsubmitted command can return without an outstanding frame;
   an indeterminate submission is never retried in place. On failure, unplug
   or restart discard outstanding tickets, notify waiters of loss and drain
   GPU, CPU and scanout access before releasing storage. Rebind with a fresh
   epoch. A stale, reordered or duplicate reply never frees another frame.

## Transport profile 1

Commands and completions use two separate single-producer/single-consumer
shared-memory rings. The command ring's only producer is the guest endpoint
and its only consumer is the device endpoint; the completion ring runs in the
opposite direction. The binding that creates each shared-memory object
initializes it exactly once before publishing it and owns its lifetime and
cache-coherence policy. A ring is byte layout:

| Offset | Content |
|---:|---|
|0|u64 monotonic producer position|
|64|u64 monotonic consumer position|
|128|`capacity` fixed slots|

The capacity is a power of two from 64 through 65,536, as required by
Ember.md section 29.4. Command slots are 64 bytes and completion slots are
64 bytes (a 32-byte completion record plus 32 reserved-zero bytes). Positions
never wrap; a slot index is
its position modulo capacity. The producer copies the complete slot before a
release store of the next producer position. The consumer acquires that
position, copies the slot into private memory, validates only the copy, and
then releases the next consumer position. Valid positions always satisfy
`consumer <= producer` and `producer - consumer <= capacity`; a violation or
position wrap is a transport violation. Quarantine the lane and drain it
rather than treating shared bytes as queue evidence.

Ring notification is outside these bytes. The guest may write a designated
doorbell only after release publication of command positions; the device may
raise the bound interrupt only after release publication of completion
positions. The rings themselves perform no allocation, kernel call, doorbell
or interrupt. A full command ring is definite non-submission, not ownership
of a frame ticket. A full completion ring is backpressure, never completion
loss: the device retains the exact receipt, publishes FIFO completions before
newer completion evidence, and retries publication as the guest consumes
slots. Internal retention does not signal the client or make the frame
compositor-ready before the ring publication exists.

### Doorbell page

Each negotiated queue pair has one doorbell page, of the guest's page size,
in the device's memory aperture. The page is never backed by memory: the
hosting machine delivers every access to the device model, which handles it
as follows.

|Access|Result|
|---|---|
|32-bit store at offset 0|The queue's notification edge. The stored value is not interpreted.|
|Any other store|Fault to the accessing processor; the lane is quarantined and the page closes.|
|Any load or instruction fetch|Fault to the accessing processor. No data is returned and no device state changes.|
|Any access after the page is stopped or closed|Fault.|

Edges coalesce: the ring positions say how much work there is, an edge only
says to look. Stopping the page is the first step of queue teardown and the
device half of revoking the grant; an edge not yet consumed is discarded.

A device that implements this advertises the `trappedDoorbell` capability
bit, which profile 1 requires. It is what makes the guest's mapping of the
page write-only: no supported instruction set has a store-only user leaf the
kernel controls, so a Tarwin guest grants a doorbell page only when the
device's enumerated contract says loads and fetches fault beneath it (Tarwin
section 22.3, Ember.md section 29.4; decisions GP-044 and GP-045). The guest's
own leaf for the page is still uncached and never executable.

## Compositing and acceptance

The opaque baseline clears the private target to black and copies each ready
surface back-to-front, clipping in widened signed coordinates at output
boundaries. Admit the whole frame before submitting work. Do not render a
duplicate surface in one transaction, sample an unready surface or release a
sampled source early. Hit testing uses the same placements in reverse order.
The baseline omits blending, HDR, transforms, cursor planes and overlays;
do not advertise them. Future profiles require negotiated versions.

Test command bytes and zero-padded completion slots independently across
guest and TVMM, read back actual Metal-rendered pixels, verify source grants,
stale completions and separate render/release, and compare composed pixels
with input geometry. The portable software provider must additionally execute
those bytes through the ring transport into readable pixels and through a
completed compositor copy before release.
A hosted device (even with real MTLCommandBuffer completion) is not booted
Tarwin, a physical display driver, a working interrupt-driven native Fence,
display mode setting, an authenticated seat router or a deadline measurement.
