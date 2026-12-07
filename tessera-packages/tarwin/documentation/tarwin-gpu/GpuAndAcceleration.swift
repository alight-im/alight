import DocKit

/// Conceptual and wire-contract documentation for Tarwin's GPU and
/// accelerator subsystem, including the KMetal driver boundary and the
/// MosaicDisplay version 1 paravirtual presentation profile.
///
/// This page is the conceptual documentation; implementation details and exact
/// API contracts are carried inline on the package surfaces it names.
@DocPage(title: "Tarwin GPU and acceleration", path: "tarwin/gpu")
enum GpuAndAccelerationGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin section 22 is the normative GPU and accelerator contract. KMetal is the graphics and accelerator API, and KMetal's `MTL4Driver` protocols are the only driver contract: a hardware family reaches the Tarwin kernel through its KMetal Tarwin adapter. The host's Metal implementation is only a hosted rendering backend used for development evidence; it is not the device contract, and no Ember contract participates in this boundary.
        """#)

        DocText(#"""
        The subsystem has three separable layers. The kernel-facing `TarwinGPU` module owns memory charging, aperture validation, context/resource/program admission, fences, doorbells, address-space proofs, user-queue composition evidence, timelines, recovery, output protection, observability, sharing, sparse residency and video-session admission. The `TarwinKMetal` module is the family-independent driver side of KMetal's contract: object tables, command recording and validation, pipelines, textures, events, presentation, capture, counters, logging and user-mode queue transports. Family backends such as `TarwinKMetalTvGpu` encode a negotiated device profile without weakening either boundary.
        """#)

        DocText("Objects, authority and memory").docHeading(1).tocID("objects-authority-memory")

        DocText(#"""
        GPU memory is charged before admission, not after use. System-backed allocations validate the exact Memory object, DMA buffer, IOMMU domain, direction, byte count, device and slot epoch as one composition. Device-local memory is physical memory over a trusted aperture and is validated before a Memory object or kernel object identity is published. Aliases and CPU mappings share the original charge; neither a dropped handle nor a failed retirement acknowledgement refunds it early. CPU-visible device memory is never executable and is drained before unbinding, footprint release or aperture removal.
        """#)

        DocText(#"""
        Contexts are epoch-bound admissions of operation classes. Render, compute, video decode, video encode, protected operations, low-latency presentation and performance access are independent authority bits in the process's current signed-executable and job-ceiling intersection. A context proof is identity for one composition step, never continuing authority after a job ceiling tightens. Reset and device loss end an epoch permanently; stale generation tickets fail rather than being reinterpreted under a replacement context.
        """#)

        DocText(#"""
        Objects have explicit usage capabilities. Scanout, sharing, rendering, blit source, blit destination, video reference and protected usage are admitted separately. Export and import create aliases to one charged allocation only through explicit rights, exact shape and live epoch evidence. Protected memory never enters capture, ordinary readback or an unprotected copy destination.
        """#)

        DocText(#"""
        `TarwinKMetalSharing` is the bridge that makes those aliases driver-visible without turning a number into a capability. Export compares the open KMetal object, the kernel resource proof, allocation identity, memory-accountant ticket, charged process, backing, protectedness, context, adapter and epoch before the registry creates an export ticket and the memory accountant begins a no-extra-charge alias as one pair; protectedness is memory shape and cannot be narrowed or added through sharing. Import revalidates the exported shape and the recipient's current executable/job entitlement intersection, then uses the imported alias ticket as the recipient object's binding. A buffer import exists only after its exact driver-allocated GPU address, byte count and device access have been validated and installed atomically by the family; a texture import exists only after the family admits the copied dimensions, format, layout, compression, sample count, mip shape and usage. If translation or texture admission refuses, neither the object, the never-visible sharing alias nor the memory alias remains. Every later use resolves both the open table object and the sharing alias again, and retirement waits for object-table destruction plus positive drain evidence rather than confusing client close with memory retirement. The allocation itself keeps exactly one owner charge throughout, while its memory-pressure aliases keep the bytes honestly visible until export and import lifetimes drain.
        """#)

        DocText(#"""
        `KMetalMemoryAccountant` is the driver-side adapter pressure ledger. It admits an allocation only with proof that the kernel process-footprint charge already succeeded for the exact process, adapter and device epoch, and it refuses a second publication of the same unique allocation under another name. System, device-local and firmware-resident bytes are accounted separately, while protected memory is an exact subset rather than a hidden pool. Aliases are generation-ticketed lifetimes and never charge bytes again. CPU mappings, GPU or DMA translations, scanout, execution, firmware and compositor references are also exact tickets; capture, debugging, compression and swap uses of protected memory are refused by form, and unprotected CPU exposure of protected memory has no admission path. Retirement closes new references immediately but leaves every byte visible in pressure reports until external references drain and the kernel charge release succeeds. The report is maintained incrementally, so taking it is constant-time rather than a scan over objects, clients or retired history.
        """#)

        DocText("Programs, pipelines and accelerators").docHeading(1).tocID("programs-pipelines-accelerators")

        DocText(#"""
        A driver holds no compiler. Source text, intermediate code and unverified machine code are refused by form. Device programs exist only as verified frozen binaries whose nonzero verifier identity and digest match the adapter family, revision and one supported engine. The evidence bytes must resolve as executable, device-readable memory of the admitting context. Program and pipeline slots close to new work at once while their memory, translation and execution uses drain behind exact completion evidence.
        """#)

        DocText(#"""
        Compute is the generic accelerator execution surface: GPUs, NPUs and other accelerator engines admit verified programs through the same boundary, with family-private operator interpretation and hardware-limit validation remaining in the family backend. Video is different because bitstream state, reference frames, reconstruction images and entropy state have object lifetime and protection rules of their own; decode and encode therefore use explicit session admission rather than ambient commands. Generic matrix, neural-network or media fast paths may extend the family command meaning only when they resolve the same validated memory, program, context, epoch and lifetime evidence; they may not bypass verification or infer authority from a hardware queue.
        """#)

        DocText(#"""
        `invokeAccelerator` is the explicit non-thread-grid accelerator command. It uses the same verified compute pipeline admission as a dispatch but does not invent a thread space for hardware whose program is a firmware operator or tensor graph. Encoding validates a family-private parameter range as device-read memory, each direct input as device-read memory, each direct output as device-write memory and optional scratch as device-read/write memory of the same live context and epoch. Writable ranges cannot overlap one another, an input or the parameters under one binding. The descriptor bytes, tensor element types, operator semantics and indirect descriptor arrays remain family validation because they are execution-time data; what the generic contract freezes is verified-program ownership, exact object bindings, access direction, writable disjointness and drain-covered lifetime. Commit therefore counts every direct tensor object and the pipeline once per command, and closing any of them before submission refuses the whole batch rather than partially admitting it.
        """#)

        DocText(#"""
        Firmware batching is ownership composition, not a merge of client authority. `GpuAcceleratorScheduler` accepts only work whose queue ownership and verified-program proof name the same process, context, device epoch, operation class and engine. Queue numbers are local object identities rather than global ordering keys, so the scheduler keys serial ordering by exact context and queue and keys completion attribution by exact process, context, queue and sequence. A batch holds at most one lane from a serial queue and batches execute in formation order, so firmware parallelism cannot reorder one queue. The scheduler keeps fixed caller-owned AVL ordering state for every exact queue with live admitted work and refuses a queue-local sequence at or below the newest sequence still owned by a live batch; the ordering guarantee is therefore enforced by the composition rather than merely by an unwritten caller convention. Its live-lane links likewise visit only occupied batch lanes rather than scanning all fixed storage, keeping lifecycle cost independent of both retired history and the maximum batch width. When lanes cross a process or context ownership boundary, admission requires trusted concurrent-work isolation evidence; without that evidence the batch remains single-ownership even if the hardware could physically run the commands.
        """#)

        DocText(#"""
        Completion evidence must name the exact batch generation, owning process, context, queue and queue-local sequence. Unknown, stale, cross-context or duplicate evidence faults the batch and is never coalesced into a neighbouring lane's success. Terminal events carry the owning process, context, program, allocation and scheduling class back to the driver, which alone maps them to the exact timeline success or failure transition. Reset and power loss publish failure for every unfinished lane exactly once; positive completion evidence already published is never rewritten as failure.
        """#)

        DocText(#"""
        `KMetalAcceleratorScheduler` is the driver-contract side of that same rule for a KMetal family implementation. A family executor does not reinterpret firmware batching metadata or shared-memory bytes: it pairs the execution engine's validated `KMetalExecutionPublication` with the verified-program table's `KMetalProgramDescription`, and the scheduler rechecks that the pair names exactly one operation class, the same engine, the same adapter and the same device epoch. Firmware completion evidence is accepted only against exact process, context, queue and queue-serial ownership. The result is that a family backend can batch GPU compute, neural-network or other accelerator lanes without ever treating batching as a shared security domain.
        """#)

        DocText(#"""
        Accelerator power management is part of the same ownership contract. Quiescing closes new admission but allows already executing work to finish. Live execution may enter suspension only when the trusted family capability and the current firmware evidence both prove exact execution-state preservation; power removal has no execution context to resume, so `.off` is reachable for live work only after that work drains or is explicitly failed. Resumption is valid only in the same device epoch. An epoch change, reset or power loss uses explicit recovery draining rather than in-place retry, so batching, firmware scheduling and power management preserve per-process memory and timeline isolation together.
        """#)

        DocText("Firmware and adapter power ownership").docHeading(1).tocID("firmware-power")

        DocText(#"""
        Firmware is trusted device state, not client-supplied program content. `KMetalFirmwareController` admits only a frozen verified image whose nonzero verifier identity, exact family and hardware revision, nonzero family interface and nonzero digest compose with memory evidence owned by the driver composition. That memory evidence names the exact allocation, translation binding, device-visible extent, access and device slot epoch. The image extent is device-read and immutable: device-writable firmware bytes would let execution redefine the authority that admitted it, and a digest over mutable bytes would be a fact about the past rather than evidence about the image.
        """#)

        DocText(#"""
        Loading, starting, stopping, reset, suspend, resume, power-on and power-off are separate one-at-a-time transactions. The family backend performs the device operation and reports both whether the operation completed and the whole state it positively observed; the controller consumes exactly one generation ticket and never lets a stale completion mutate a later transaction. The distinction matters when the requested and refused states are the same: a stopped-state reply proves a reset only when the device also says the reset operation completed. An honest refusal is exact state, not success: a stop request may end with the firmware still running, and power-on may end still off. Unknown firmware state or a reply impossible for the transaction is loss evidence, because retrying an indeterminate firmware operation would violate exact ownership.
        """#)

        DocText(#"""
        Firmware image memory lifetime is independent of whether the image is currently executing. Every start transaction counts one device reference before the family may install state, including a start that is later refused. That count leaves only through positive device and IOMMU drain evidence. Closing an image ends new starts immediately but releases neither memory nor fixed slot storage while start references or translations remain. `GpuKMetalFirmwareMemoryComposition` pairs those controller references with the memory accountant's exact firmware uses, so admission rollback, start drain, image retirement and final charge release cannot diverge across the two owners. This keeps reset, power transition and driver teardown from turning a firmware unload into backing reuse while the device can still reach it.
        """#)

        DocText(#"""
        Adapter power management is ordered evidence rather than a side effect of firmware messages. Power-off is admitted only from stopped firmware. A running adapter may enter suspension with live execution only when the trusted adapter capability and the current driver evidence both prove bit-exact execution-state preservation; otherwise execution must already be drained or absent. Resume succeeds only into the exact state from which the adapter suspended. Reset may adopt a newer device epoch only after positive completion to stopped state, so work admitted in the old epoch cannot reinterpret the replacement as continuation. Power removal outside the admitted power-off transaction and firmware faults whose state cannot be reconstructed exactly are terminal loss for the epoch; execution objects separately fail their outstanding timelines exactly once.
        """#)

        DocText("User-mode queue transport").docHeading(1).tocID("user-mode-queue-transport")

        DocText(#"""
        Commands and completions travel on two separate single-producer/single-consumer shared-memory rings. The command ring's only producer is the guest endpoint and its only consumer the device endpoint; the completion ring runs in the opposite direction. The binding that creates each shared-memory object zeroes and initializes it exactly once before publishing either endpoint and owns its lifetime and cache-coherence policy. Each ring has a cache-line-separated monotonic producer position at byte 0, a cache-line-separated monotonic consumer position at byte 64, and fixed slots beginning at byte 128. Capacity is a power of two from 64 through 65,536. KMetal family profiles use exact 64-byte or 128-byte slots. Positions never wrap; the slot index is position modulo capacity.
        """#)

        DocCode(#"""
        ring layout:
          byte 0    u64 monotonic producer position
          byte 64   u64 monotonic consumer position
          byte 128  capacity fixed-size slots
        valid positions:
          consumer <= producer
          producer - consumer <= capacity
        """#, language: "text")

        DocText(#"""
        The producer copies the complete slot before a release store of the next producer position. The consumer acquires that position, copies the slot into private memory, validates only that private copy and then release-publishes the next consumer position. A regression, capacity-window violation, external rewrite or position wrap is transport corruption. The lane is quarantined and drained; later shared-memory bytes cannot rehabilitate the lost ordering evidence.
        """#)

        DocText(#"""
        Ring notification is outside ring bytes. A client may write its designated doorbell only after release publication of command positions. A device may raise the bound interrupt only after release publication of completion positions. Edges coalesce because positions are authoritative. The rings themselves allocate nothing, call no kernel service and perform no doorbell or interrupt.
        """#)

        DocText(#"""
        `KMetalUserRing` is the byte-exact endpoint primitive. `KMetalUserQueueClient` and `KMetalUserQueueDevice` are the serialized lane composition above it. The client half publishes at most one command per submission and invokes its doorbell hook only after publication; a full valid command ring is definite non-submission and raises no edge. The device half consumes a command only when a bounded ownership record exists for its terminal evidence. That record carries the command through execution ownership and then carries the exact private completion bytes until they can be published. Completion evidence therefore has FIFO retention with no loss and no newer-evidence bypass when the completion ring is full. Interrupts are emitted only after at least one completion position is actually release-published.
        """#)

        DocText(#"""
        This ownership rule is the important difference between a ring and a queue. Copying a command out of the ring is acceptance into driver ownership, and every accepted command must receive success or failure exactly once. The fixed record capacity is a negotiated admission bound: when every record is active or retaining completion evidence, the next command stays ringed as honest backpressure. It is not consumed, dropped or completed speculatively.
        """#)

        DocText("Explicit command queues and destruction").docHeading(1).tocID("command-queues")

        DocText(#"""
        Ring transport is not the command-queue object contract. `KMetalCommandQueueTable` publishes explicit queue generations bound to one authenticated process, adapter, context and epoch, one nonzero family engine, exact admitted operation classes, fixed priority and an optional nonzero trusted work interval. Priority and engine have no mutation operation. Replacing either means draining one generation and publishing another, so priority changes never reorder work the device already consumed. Realtime priority requires the driver's current realtime scheduling authority at creation and again whenever a use begins; a GPU operation bit is not scheduler authority. Realtime and low-latency presentation queues additionally consume adapter-owned admission capacity while thermal admission is open, remain closed to new uses while thermal admission is closed, and become stale when the trusted admission authority epoch is replaced. Their capacity is returned only by ordered drain and generation release, never by client close or by tightening a policy number.
        """#)

        DocText(#"""
        Closing a command queue ends admission immediately but does not release device ownership. The table then walks the section 22.8 rule 7 teardown order as positive family evidence: stop notification, stop interrupts, stop device consumption, drain GPU access, drain CPU access and invalidate device/IOMMU mappings. A completed step is never repolled for that generation and later evidence is not consumed behind an incomplete earlier step. GPU drain cannot honestly complete while execution uses remain counted. The generation is released only after mapping invalidation, and only then may queue memory leave or be reused; stale references fail under generation comparison rather than resolving into replacement storage.
        """#)

        DocText("Validated command execution ownership").docHeading(1).tocID("command-execution")

        DocText(#"""
        `KMetalExecutionEngine` is the family-independent owner between a committed command buffer and a device engine. It does not treat encoding, a shared ring position, the existence of a local object or a deadline as execution. Admission revalidates the frozen private command records against the live context and device epoch, the exact queue generation, the engine identity, the queue and context operation masks, the family command validator, a strictly increasing queue-local serial and an exact nonzero work-interval/deadline pair when a deadline is carried. Pipeline commands must name programs admitted for the same engine. Only after those proofs does the executor count one queue use and return a generation-tagged execution ticket.
        """#)

        DocText(#"""
        Timeline operations are part of admission rather than annotations. A wait must resolve with wait authority and a signal with signal authority through the driver's object resolver. Signal values are nonzero and strictly increasing in formation order for each timeline identity; an equal or lower value is a regression even when the device has not yet run the earlier work. The executor publishes the oldest owned execution only after every wait is reached, preserving serial ordering even when a family completion ring is unordered. It is deliberately conservative because correctness of ownership is the portable contract; family firmware parallelism must still preserve these queue and timeline facts.
        """#)

        DocText(#"""
        Completion evidence is exact attribution. It must name the active execution ticket, the published queue serial and a previously unfinished command index. Positive evidence is never rewritten, while duplicate, stale, foreign or out-of-range evidence faults that execution instead of completing neighbouring work. When every command is terminal the executor delivers signal operations once in submission order, ends the queue use once and publishes one terminal event carrying success or failure. Admission also holds an exact execution lease on the command buffer's caller-owned record storage; every finish overload refuses while that lease exists, so object memory cannot drain because a family called finish early. The lease is released only after drained terminal ownership and only to the same record storage. A failed batch still advances its signal points as failure so no waiter is left indeterminate. Quiescing closes new admission, suspension accepts no completion evidence, and resumption is valid only for the same device epoch with positive execution-state preservation when work was active. Reset and power loss fail unfinished ownership exactly once without rewriting positive command evidence, and retirement releases fixed storage only after the lease ends and the caller proves that software, completion-ring, trace and diagnostic references are gone.
        """#)

        DocText("Fault reports and recovery evidence").docHeading(1).tocID("fault-reports")

        DocText(#"""
        `KMetalFaultReport` is the privacy-preserving diagnostic shape for memory faults, command errors, firmware faults, hangs, transport corruption, reset, removal, power loss and protection failure. It carries the narrowest honest scope, adapter identity, context and queue where known, queue-local command serial only for command scope, fault kind, address class and recovery possibility. It has no surface for command bytes, pixel or backing memory, register dumps, host pointers or a raw fault address. Zero is an honestly unknown identity, never a null object wildcard.
        """#)

        DocText(#"""
        Identity shape is scope-dependent. A command report must know context, queue and nonzero serial. A queue report must know context and queue but cannot pretend one command was exact. A context report must know its context and cannot name a serial. Engine and device reports cannot name a serial, though they may carry context or queue identities the hardware honestly knows. Fixed report storage retains reports oldest first and refuses overflow rather than overwriting unreported evidence; widening or merging independent faults is a recovery decision, not something report transport may guess.
        """#)

        DocText("Presentation and compositor ownership").docHeading(1).tocID("presentation")

        DocText(#"""
        A display output is compositor-owned: a mode and a pool of private backbuffers. Output configuration, z-order, focus, rotation and mode selection are not application GPU commands. A mode change, hot unplug or compositor restart retires the old output generation and input map. Scanout never rewrites a backbuffer still being scanned, and hardware that cannot supply the required isolation refuses the operation.
        """#)

        DocText(#"""
        A surface grant binds one process, one authenticated GPU context, one compositor, a nonzero context-local surface identity, a non-repeating slot epoch, format and dimensions. Wire identities are local names, not capabilities or addresses. System or device-local backing is charged once before admission; mappings drain before refund. A blit source must be separately retained readable image memory in the same context, disjoint from the writable destination, with exact size and format. Authority is never inferred from a guessed ID, an untrusted process number or a visible window.
        """#)

        DocText(#"""
        A VM scanout, or each individual guest window including an Android window, is a separate surface. MosaicDisplay can place those surfaces beside native windows, but the VM receives no physical connector, global input stream or another application's pixels. TVMM owns guest-agent mapping and injection. Input reaches a surface only with a live input grant, using the topmost hit surface in the latched layout and that surface's local pixel coordinates. Revoking a surface or output, or changing focus, invalidates pending routing; keyboard input additionally requires the seat's current focus grant. Clipboard, camera, audio and file-picker grants are independent and are not encoded in this interface.
        """#)

        DocText(#"""
        Presentation has two distinct completion facts. GPU completion means the device finished rendering and ownership passes to the compositor. Compositor release means the compositor no longer samples the source. A copy into private scanout storage releases inputs only after the copy itself completes on the GPU. Queueing, dispatch, a deadline's arrival or a host command-buffer callback is never a substitute for those exact ownership transitions. A frame still hidden behind queue timeline waits when its deadline arrives never enters the device: its timeline point fails explicitly, its never-submitted source is released, and the serial queue remains usable. A late GPU completion is only a performance miss once the frame was already published honestly; it is never licence to publish after the deadline, drop ownership or reuse memory early.
        """#)

        DocText("MosaicDisplay profile 1").docHeading(1).tocID("mosaicdisplay-profile-1")

        DocText(#"""
        MosaicDisplay version 1 is a deliberately limited real presentation profile, not a complete KMetal API or host firmware ABI. It is negotiated at context setup with no silent fallback. The profile carries single-sample linear BGRA8 two-dimensional images, no scaling, dimensions from 1 through 16,384 pixels on each axis and one outstanding frame per surface. A clear fills the destination with one pixel value; a blit copies the complete image. A hosted Metal provider implements those semantics with a render pass or blit encoder. The portable software provider implements exact memory fills and copies as the reference backend on every architecture. Neither provider makes queueing itself completion, and neither executes user shader code on this path. Unsupported formats, shader features and opcodes fail rather than executing user code or bypassing verification.
        """#)

        DocText(#"""
        Work is submitted only on a prebound queue with monotonic nonzero 64-bit serials. Gaps are allowed; wrap is not. A trusted presentation work interval supplies a monotonic nonzero deadline and aligns scheduler donation with the driver's workers. Work for a retired epoch is rejected. The exported fence is signaled only for a frame the device actually completed.
        """#)

        DocText("MosaicDisplay command record").docHeading(2).tocID("mosaic-command")

        DocCode(#"""
        64-byte little-endian TMS1 command:
          offset 0   4 bytes   ASCII TMS1
          offset 4   u16       version 1
          offset 6   u16       opcode: 1 clear+present, 2 blit+present
          offset 8   u64       slot epoch
          offset 16  u64       serial
          offset 24  u64       surface
          offset 32  u64       local source image for blit; zero for clear
          offset 40  u64       nonzero work-interval deadline
          offset 48  u32       linear BGRA8 pixel for clear; zero for blit
          offset 52  u32       exact grant width
          offset 56  u32       exact grant height
          offset 60  u32       reserved zero
        """#, language: "text")

        DocText("MosaicDisplay completion record").docHeading(2).tocID("mosaic-completion")

        DocCode(#"""
        32-byte little-endian TMC1 record, carried in a zero-padded 64-byte slot:
          offset 0   4 bytes   ASCII TMC1
          offset 4   u16       version 1
          offset 6   u16       phase
          offset 8   u64       epoch
          offset 16  u64       serial
          offset 24  u64       surface
          bytes 32…63           reserved zero, validated before interpretation
        """#, language: "text")

        DocText(#"""
        No unbound mailbox may supply a completion. Phase 1 is exact successful GPU completion. Phase 2 is compositor release, only after phase 1 and only once. Phase 3 is terminal failure: retained mappings are quarantined, outstanding tickets are discarded, waiters are told of loss and GPU, CPU and scanout access drain before storage leaves. A provably unsubmitted command may return without an outstanding frame, but an indeterminate submission is never retried in place. A stale, reordered or duplicate receipt never frees another frame.
        """#)

        DocText("Doorbell page").docHeading(1).tocID("doorbell-page")

        DocText(#"""
        Each negotiated queue pair has one doorbell page in the device aperture. The page is never backed by memory: every access reaches the device model. Exactly one aligned 32-bit store at offset 0 is the notification edge and its value is not interpreted. Any other store faults and quarantines the lane. Every load or instruction fetch faults, returns no data and changes no device state. Every access after the page is stopped or closed faults. Stopping the page is the first teardown step and discards an unconsumed edge.
        """#)

        DocText(#"""
        This trapped-doorbell contract is what permits the guest mapping: no supported instruction set gives the kernel a store-only user leaf, so ordinary device memory is never exposed as a user doorbell. The device-model guarantee that loads and fetches fault beneath the page supplies the missing enforcement. The guest leaf remains uncached and never executable.
        """#)

        DocText("tessera.tvgpu device interface").docHeading(1).tocID("tvgpu-device-interface")

        DocText(#"""
        `tessera.tvgpu` is a memory-mapped platform device, never virtio and never a PCI function. Firmware describes one contiguous uncached MMIO region plus one interrupt per lane. Page 0 is the control page. Lane i occupies a 64 KiB slot beginning at byte `65536 * (i + 1)`; its doorbell page is at the slot base and the rest of the slot is not present. The fixed stride supports guest page sizes through 64 KiB.
        """#)

        DocText(#"""
        Every MMIO access is exact-width and naturally aligned. Narrow, wide, misaligned or out-of-range accesses fault and change nothing, apart from the doorbell rules above. Loads and stores to unlisted control-page offsets fault. Values are little-endian. The device model mediates every access; none of these bytes are backed by memory the guest can read or write underneath it.
        """#)

        DocCode(#"""
        control page identity:
          offset 0   u32  ASCII TVG1
          offset 4   u32  interface version 1
          offset 8   u64  feature bits; mosaicDisplay1, userModeQueue and trappedDoorbell set
          offset 16  u32  maximum command-ring capacity
          offset 20  u32  maximum receipt-ring capacity
          offset 24  u32  lane count, 1…64
          offset 28  u32  reserved zero
          offset 32  u64  nonzero live device epoch, advancing on reset or power loss
        """#, language: "text")

        DocCode(#"""
        per-lane negotiation registers:
          offset 64   u32  LANE_SELECT
          offset 68   u32  LANE_STATUS: 0 idle, 1 live, 2 quarantined
          offset 72   u64  LANE_EPOCH, nonzero exactly while live
          offset 80   u64  REQ_FEATURES
          offset 88   u32  REQ_COMMAND_CAPACITY
          offset 92   u32  REQ_RECEIPT_CAPACITY
          offset 96   u64  REQ_CLIENT
          offset 104  u64  REQ_CONTEXT
          offset 112  u64  COMMAND_RING_BASE
          offset 120  u64  RECEIPT_RING_BASE
          offset 128  u32  NEGOTIATE; store 1 to evaluate atomically
          offset 132  u32  NEGOTIATE_RESULT: 0 unevaluated, 1 accepted, 2 refused
          offset 136  u32  LANE_RESET; store 1 for terminal teardown
          offset 140  u32  reserved zero
        """#, language: "text")

        DocText(#"""
        `LANE_SELECT` chooses the lane addressed by offsets 72…192; storing a value outside the lane count faults. Negotiation registers are writable only while the selected lane is idle; a store on a live or quarantined lane faults and changes nothing. Evaluation is atomic: exact version 1, no unknown feature bits, capacities within advertised maxima, nonzero identities, 128-aligned ring bases of exactly the required byte count, disjoint rings, no overlap with another lane's rings or backing and every byte inside memory the machine gives the device. The ownership evaluation completes before any ring byte is written. Refusal changes nothing and may be rewritten; acceptance zeroes the rings, publishes a fresh nonzero lane epoch bound to the current device epoch and binds the lane's doorbell page.
        """#)

        DocText(#"""
        `LANE_RESET` is terminal teardown. The doorbell closes first; a valid published but unconsumed command and every uncompleted frame receive exact failure ownership; the lane returns to idle only after GPU and scanout access drains. A lane that misuses its doorbell or corrupts its rings is quarantined, and reset is what returns it to idle. A lane epoch never survives device reset or power loss.
        """#)

        DocCode(#"""
        per-lane image registration:
          offset 144  u64  REG_ID
          offset 152  u64  REG_BASE, page-aligned guest-physical backing
          offset 160  u64  REG_BYTES
          offset 168  u32  REG_WIDTH
          offset 172  u32  REG_HEIGHT
          offset 176  u32  REG_SUBMIT: 1 image, 2 retire, 3 lane surface
          offset 180  u32  REG_RESULT: 0 unevaluated, 1 accepted, 2 refused
        """#, language: "text")

        DocText(#"""
        Registration is the only resolution mechanism for surface and blit-source identities. Its registers are writable only while the lane is live because registration binds that lane's context; a store on an idle, quarantined or tearing-down lane faults and changes nothing. An image is exact linear BGRA8 with dimensions in range, tightly packed leading pixels inside the registered byte count and backing wholly inside machine memory. Duplicate live identities, foreign memory, unaligned bases, short backing, overlap with ring memory or overlap with another lane's backing refuse. Aliases inside the owning lane may register and are charged once, but overlapping source and destination of one blit remain invalid.
        """#)

        DocText(#"""
        A lane has exactly one live presentation surface. Registering a surface also registers it as an image for blit-source resolution, and a second live surface registration refuses. A first command before surface registration receives exact failure rather than presenting to a guessed target. Retirement is refused while a frame sampling or presenting the image is outstanding; afterwards the identity resolves nothing and re-registration is a fresh registration, never continuation. Lane teardown or a device epoch change retires every registration after the same drain.
        """#)

        DocText("Interrupts and compositing").docHeading(1).tocID("interrupts-compositing")

        DocText(#"""
        Lane i's completion interrupt is interrupt i of the firmware description. It is raised only after release publication of that lane's receipt-ring position, never for command consumption, negotiation or a doorbell edge, and never when the position did not advance. Interrupt edges coalesce exactly as doorbell edges do.
        """#)

        DocText(#"""
        The opaque baseline compositor clears the private target to black and copies ready surfaces back to front, clipping in widened signed coordinates at output boundaries. The whole frame is admitted before work is submitted. A duplicate surface in one transaction, an unready surface or early source release is invalid. Hit testing uses the same placements in reverse order. Blending, HDR, transforms, cursor planes and overlays are absent from the baseline and are not advertised; future profiles require negotiated versions.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Profile conformance tests command bytes and zero-padded completion slots independently across guest and TVMM, reads back actual host-rendered pixels, verifies source grants, stale completions and separate render/release ownership, and compares composed pixels with input geometry. The portable software provider additionally executes those bytes through the ring transport into readable pixels and through a completed compositor copy before release.
        """#)

        DocText(#"""
        Hosted tests prove wire bytes, object lifetime, ordering, refusal behavior, memory fills/copies and host-rendered pixels. They do not prove a booted Tarwin kernel, physical display control, native interrupt-driven fences, authenticated seat routing or deadline performance. QEMU conformance can prove the paravirtual guest path on the machine it executes, but hardware-family acceleration still requires a real KMetal family adapter beneath `MTL4Driver` and a kernel composition that registers the queue, doorbell, fence, memory and address-reservation providers.
        """#)
    }
}
