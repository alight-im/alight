import DocKit

/// Conceptual subsystem page for Tarwin's hypervisor object model, feature
/// admission and virtual interrupt delivery.
@DocPage(title: "Tarwin hypervisor object and admission model", path: "tarwin/hv/model")
enum TarwinHypervisorModel {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin exposes virtualization as kernel objects with a typed train-private syscall surface. A virtual machine is the resource and protection boundary; a virtual CPU is an owned execution object within it. The VMM never fabricates machine capability. Creation policy is evaluated by the kernel from three independent inputs: the caller's entitlement and object/resource capacity, the machine-wide intersection of processor evidence, and the exact guest configuration being requested. This separation is what keeps userspace flexibility from becoming a security claim.
        """#)

        DocText("Objects and ownership").docHeading(1).tocID("objects")

        DocText(#"""
        `VirtualMachine.create` carries architecture, guest physical address width, CPU feature set, interrupt-controller kind, confidential mode and nested virtualization in one immutable admission input. Address width is limited to the architecture-independent create contract — 32 through 52 bits, the range every stage-two translation, context-migration and confidential-memory encoding admits — before architecture policy runs; the interrupt controller must be the architectural controller for the architecture (`vGICv3+ITS` on aarch64, local APIC on x64 and AIA/IMSIC on rv64). Memory mappings and dirty logging are operations on the machine object. A vCPU has one creator thread, one run owner and independent request-exit state, so cancellation is race-free against an entry that is already in the architecture run loop.
        """#)

        DocText(#"""
        The machine limit and vCPU limit are capability envelopes, not performance tuning knobs. A machine is admitted only while fewer than the architectural machine-object bound is live, and a vCPU object is admitted only below the architectural vCPU-object bound. These bounds are fixed by the ABI so resource exhaustion has deterministic behavior instead of depending on the processor count of the host used for testing.
        """#)

        DocText("Feature-set meaning").docHeading(1).tocID("features")

        DocText(#"""
        The CPU feature word is not a bag of implementation bits. On x64 it is the closure defined by `X64GuestFeatures`; on aarch64 it is `ArmGuestFeatures`; on rv64 it is `RVGuestFeatures`. Unknown groups are malformed input. A group that lacks the architectural state it depends on is also malformed input: MTE3 cannot exist without MTE2, and the exposed SME2 profile cannot exist without SVE2's vector state. Only after this closure validation does the kernel ask whether the machine-wide host intersection contains the requested closure.
        """#)

        DocText(#"""
        This gives callers two distinct, testable answers. `.invalid` means the request cannot have a coherent architecture meaning on any host. `.featureUnavailable` means the request is coherent but the current machine cannot prove it everywhere. Machine control capabilities that the specification treats independently — direct interrupt injection, nested virtualization and confidential isolation — remain outside the CPU feature groups, preventing a CPU feature bit from silently implying a hypervisor or memory-isolation capability.
        """#)

        DocText(#"""
        Every optional host capability is intersected across all processors before admission. Heterogeneous evidence is never used to admit a machine that could migrate a vCPU onto a processor missing part of the promised contract. Nested virtualization has the stricter requirement of a single uniform nested-control architecture machine-wide: aarch64 FEAT_NV2, x64 VMX VMCS shadowing, x64 nested SVM or rv64 nested-H evidence cannot be mixed within one logical machine.
        """#)

        DocText("Interrupt controller in the kernel").docHeading(1).tocID("interrupt-controller")

        DocText(#"""
        The kernel owns the architectural interrupt controller because delivery is part of vCPU execution, not a device emulation detail left to userspace. On rv64 that controller model includes IMSIC guest interrupt files. The file has pending and enabled bitmaps for identities 1 through the configured last identity, with zero reserved. The lowest pending-and-enabled identity strictly below the threshold is selected; a zero threshold means no priority ceiling. Delivery enable gates only the outgoing interrupt line, never TOPI visibility or claims.
        """#)

        DocText(#"""
        The rv64 indirect-register interface preserves the architecture's exact pairing and read-modify-write behavior. EIDELIVERY is selector `0x70`, EITHRESHOLD selector `0x72`, EIP registers begin at `0x80` and EIE registers at `0xc0`. On a 64-bit file an EIP/EIE indirect access names an even register and covers that register plus the adjacent odd register as one 64-bit pair. An odd register number is invalid. Writes are masked bit-for-bit; bit zero of the first pair is read-only zero because interrupt identity zero is reserved. This bit-level behavior matters because the file is architectural state that nested guests may inspect and modify.
        """#)

        DocText(#"""
        TOPEI is not a selectable indirect register. Its payload repeats the selected identity in the identity and priority fields because IMSIC priority is the identity itself. A read has no side effect; a write with any nonzero write mask claims the currently selected identity even if the data being written is zero. Reset clears delivery control, threshold and enable bits while retaining pending edges already accepted from message-signalling writes. This is the observable behavior a guest depends on when it reprograms the file after a device reset.
        """#)

        DocText("GICv4.1 direct-injection command synchronization").docHeading(1).tocID("gicv4-physical-its")

        DocText(#"""
        Direct injection is correct only when software state and physical ITS state commit in the same order. Tarwin's physical-ITS coordinator publishes each bounded command batch transactionally and ends it in the v4.1 VSYNC that proves the preceding commands complete. A publication failure is clean pre-commit state and may be retried. An unknown completion is different: hardware may already have consumed some or all of the batch, so the coordinator quarantines itself instead of issuing dependent commands or pretending the vPE state is known. Recovery is explicit and requires queue reset plus evidence that every affected vPE is quiescent.
        """#)

        DocText(#"""
        The coordinator owns ordering rather than device policy. VMAPP changes software residency only after synchronization; VMOVP for a migrated thread is synchronized before the redistributor write that makes the vPE resident; route MAPTI/MOVI/DISCARD and INVALL operations are likewise mirrored through completion-proven batches. The machine composition supplies the actual memory-mapped queue, doorbell and completion wait, keeping board-specific interrupt transport out of the hypervisor state machine.
        """#)

        DocText("x64 APIC backing pages").docHeading(1).tocID("apic-backing")

        DocText(#"""
        APICv/AVIC backing pages are hardware-owned architectural state, not a second software interrupt controller. On AMD AVIC the backing page can receive IRR bits while a target is entered and can hold the completed value of an unaccelerated APIC write. Intel APICv similarly owns the virtual-APIC page while VMX non-root execution is active: posted-interrupt processing can commit IRR bits there, virtual-interrupt delivery can consume them into ISR, virtualized EOI can clear ISR, and register virtualization can complete value-only APIC writes without an exit. Tarwin keeps routing, arbitration, startup-IPI state and timer behavior in the in-kernel local-APIC model, then publishes that model before entry and imports only the facts hardware has committed at the exit boundary. This prevents the most important posted-interrupt race: once hardware has written an IRR bit for a target that is not running, software must wake that target but must never execute the same IPI command again.
        """#)

        DocText(#"""
        The backing-page map is machine-owned pinned storage indexed by vCPU. Intel validates the virtual-APIC pages and the separate naturally aligned 64-byte posted-interrupt descriptors as one machine-wide placement: neither object may alias another vCPU's backing memory. The pinned APIC-access page is host memory backing the guest architectural APIC page, not the virtual-APIC page; the EPT composition must map guest physical 0xfee0_0000 to exactly that host page. Before entry the machine atomically claims and clears the descriptor's posted-vector and outstanding-notification bits into software IRR state; a concurrent post after a word's atomic exchange remains in the descriptor for the next synchronization. The VMCS composition is all-or-nothing. A vCPU that supplies backing receives the TPR shadow, virtualized APIC accesses and x2APIC MSRs, APIC-register virtualization, virtual-interrupt delivery and posted interrupts together; a processor missing any part of that composition is not exposed as a half-accelerated machine. EOI-exit bitmaps are programmed so every external vector's virtualized EOI is observed at the boundary where software priority state must agree with hardware.
        """#)

        DocText(#"""
        Intel delivery synchronization is a state transition, not a bitmap copy. New IRR bits are fixed edge-triggered interrupts hardware committed while the vCPU was entered. A software IRR bit that vanished from backing while the corresponding ISR bit appeared was consumed by virtual-interrupt delivery; it moves exactly once from pending to in service. An in-service bit that vanished was ended by virtualized EOI. Low exception-vector bits in either hardware bitmap are corruption and fail closed. Value-only register bytes are imported through the ordinary APIC capture/restore validator rather than trusted as hardware-shaped data.
        """#)

        DocText(#"""
        The backing-page map is machine-owned pinned storage indexed by vCPU. Pages must be nonzero, naturally aligned and distinct; malformed backing evidence fails the affected vCPU rather than silently dropping an interrupt. AVIC incomplete-IPI failures remain split by cause. Invalid type and invalid target mean hardware consumed nothing, so software may route the complete command once. Target-not-running means hardware already committed valid fixed edge-triggered IRR bits, so Tarwin imports exactly those bits and reports the wake. An invalid backing page is machine-state corruption and terminates the vCPU.
        """#)

        DocText(#"""
        Unaccelerated backing-page accesses preserve the two architectures' different completion evidence. AMD trap writes are instruction-complete when the exit occurs; the kernel reads the completed architectural value and applies its side effects exactly once, while fault accesses are decoded as scalar MOV-family instructions. Intel separates an after-the-fact APIC-write exit from an APIC-access exit. The former already committed bytes to the virtual-APIC page, so software applies only the architectural side effect — most importantly exactly one interrupt-command send — without stepping RIP again. The latter is decoded and emulated as an access that has not completed. Vector moves and multi-effect instructions remain outside the accelerated path's scalar authority and fail closed rather than inventing a memory effect.
        """#)

        DocText("Architectural time virtualization").docHeading(1).tocID("time-virtualization")

        DocText(#"""
        x64 guest time is one exact transformation on both virtualization families: the host timestamp counter is multiplied by the hardware fixed-point ratio, then the architectural additive offset is applied with wrapping 64-bit arithmetic. VMX stores its 16.48 multiplier in the VMCS. SVM stores no ratio in the VMCB: the ratio is per-physical-CPU MSR state and therefore belongs to the low-level VMRUN entry sequence. `SVMProcessor.enter` receives the exact 8.32 value it must install atomically with entry. An unscaled vCPU on ratio-capable hardware programs identity rather than inheriting a ratio left behind by a previous vCPU on that CPU; hardware without the facility never offers a differently scaled guest.
        """#)

        DocText(#"""
        The software-visible clock paths use the same transformation as hardware. RDMSR and saved register-set TSC values are scaled host time plus the offset; WRMSR and migration restore choose the additive offset against the scaled host count, never the raw count. TSC-deadline conversion is inverted through the ratio at the caller's sampled host instant and rounds forward, so a virtual timer cannot fire before the guest-visible deadline. This is what lets one machine migrate between processors while preserving the frequency contract it was created with.
        """#)

        DocText("Translation shootdowns and identifier reuse").docHeading(1).tocID("translation-maintenance")

        DocText(#"""
        Unmapping or reducing permissions on guest memory is two different proofs. Detaching the stage-two table entry stops new hardware walks from using the mapping; it does not erase combined or stage-two translations already cached by physical CPUs. Tarwin therefore treats the backing extent as quarantined until every CPU in the translation-holder snapshot has completed the architecture invalidation. The snapshot is taken when the mutation begins, new translation-holder CPUs admitted while it is active are included before they may enter, and a failed invalidation is simply not recorded. There is no success-by-timeout path: memory remains quarantined until the final CPU completion is exact.
        """#)

        DocText(#"""
        The hypervisor composes tarwin-mm's ticketed translation-shootdown primitive rather than maintaining a second CPU-mailbox protocol. One shootdown generation is active per coordinator; target mailboxes capture the residency snapshot before IPI delivery, and completion is evidence that every requested CPU acknowledged after its local invalidation and barriers. `GuestExtent.retireAsync` stores the exact odd ticket in the extent while it is pending. A later poll cannot re-detach the interval, IPI delivery alone cannot release backing, and completion of a different ticket fails closed with the pin still quarantined. `GuestTranslationRevocation` is the hypervisor-side composition object: it binds one VMID, VPID/EPT or G-stage ASID context identity to the pinned coordinator and drives `retireAsync` with the exact validated page extent. Whole-context invalidation uses the same coordinator but has no backing extent: `invalidateContext` targets every CPU in the context-residency snapshot and returns the ticket that must complete before the allocator may reissue that identifier for a different virtual machine. The machine composition supplies the actual INVEPT/INVVPID, INVLPGA/TLB control, Arm TLBI or RISC-V HFENCE delivery.
        """#)

        DocText(#"""
        Intel VPIDs are freshness tokens, not capabilities. A VPID machine keeps one allocator per logical CPU. A vCPU may reuse its VMCS identifier only when the numeric identifier, allocator generation and stable CPU-pool owner all match that CPU's live pool; the owner matters because two pools can otherwise issue the same number in the same generation. Migration or evidence mismatch allocates a new nonzero identifier. When the pool wraps, no identifier is consumed until all-context INVVPID succeeds on that CPU; generation arithmetic is not allowed to wrap because equality is the entire freshness proof. A machine configured for VPIDs cannot enter through the older no-pool run path, making misuse fail closed before guest entry rather than after stale translations have been consumed.
        """#)

        DocText(#"""
        Arm VMIDs use the same generation discipline with a different ownership scope. A VMID is the machine's stage-two translation context, shared by its vCPUs and valid across migration while its generation is live. Zero is reserved as the no-assignment sentinel; uniform hardware evidence selects the 8-bit or 16-bit identifier space. Tarwin uses kcore's generation allocator rather than a naive counter: an identifier active on a CPU is reserved across generation transition, every CPU owes one local VMID invalidation before installing in the new generation, and a sleeping VM whose old number was reissued receives a different number when it next runs. Migration alone does not allocate a new VMID, because same-generation cached entries still describe the same virtual machine, but generation transition always revalidates the lease before entry. A VMID machine cannot enter through the no-allocator run path; the entering CPU installs the leased VTTBR VMID only after any required local invalidation has completed.
        """#)

        DocText(#"""
        AMD ASIDs use the same ownership rule with SVM's architectural flush point. One pool belongs to one physical CPU; a lease is numeric ASID, generation and pool owner together. A dynamic-ASID machine cannot enter through the static no-pool run path. Migration or generation mismatch allocates before VMRUN, and pool wrap sets TLB_CONTROL exactly once: the first successful VMRUN consumes the all-ASID flush and the bit is cleared before any later VMRUN in the same slice. Repeating the flush would only cost performance, but failing to consume it exactly at the reuse boundary would be a correctness bug.
        """#)

        DocText(#"""
        rv64 VMIDs follow aarch64's machine-wide ownership shape rather than SVM's per-CPU shape because hgatp.VMID names the virtual machine's G-stage context. Machine composition uses the minimum implemented width reported across every hart, rejects absent or out-of-field width evidence and admits the feature only when the nonzero identifier space is strictly larger than the entering-hart count; zero remains reserved and generation wrap needs that headroom. A lease is shared by all vCPUs of the machine and is stable across migration within one generation. Generation transition reserves identifiers active on harts, makes each hart owe one local HFENCE.GVMA before its next install and never reuses a sleeping VM's old number underneath a new owner. A VMID machine cannot enter through the no-allocator run path; the entering hart writes hgatp's VMID only after any required invalidation has completed.
        """#)

        DocText("Assigned-device MMIO in stage two").docHeading(1).tocID("device-mmio-stage-two")

        DocText(#"""
        Device assignment does not turn an MMIO aperture into ordinary guest RAM merely because both occupy the guest physical address space. The hypervisor publishes device leaves with the architecture's non-cacheable/device memory type while preserving the same read and write permission bits used for RAM. On aarch64 the stage-two descriptor carries Device-nGnRE directly in memory-attribute field one. On Intel EPT the descriptor memory type is UC. On AMD NPT the leaf carries the x64 nested PAT encoding for UC. On rv64 the leaf selects PBMT IO when uniform Svpbmt evidence exists; when the extension is absent the PBMT field remains zero because it is reserved, and the physical aperture's PMA supplies the device ordering. In every format execute is refused before publication: instruction fetch from MMIO is not a normal-memory operation, and a hypervisor cannot emulate device execution safely by making the aperture cacheable.
        """#)

        DocText(#"""
        The distinction is semantic rather than a cache tuning hint. A device leaf belongs to the isolated aperture proven by device ownership and assignment, while a RAM leaf belongs to a pinned memory object; the table implementation only proves the two cannot alias its own table arena. Nested stage-two walkers decode device leaves as translations with their exact permissions rather than rejecting their memory type as corruption. Permission repair used by write tracking preserves the leaf's memory class: rearming or clearing a write trap may alter access bits, but it must never silently turn Device-nGnRE, UC or PBMT-IO memory into write-back RAM. This is the composition point at which §23.5's MMIO assignment requirement becomes an architectural mapping contract.
        """#)

        DocText("Dirty memory and run exits").docHeading(1).tocID("dirty-memory")

        DocText(#"""
        Dirty memory is exposed to the typed syscall train as a little-endian bitmap of exact page order, with at most the bounded scratch-word capacity of the machine call. Internal ring or radix evidence may be richer, but the ABI contract remains bitmap-only; no user-visible object depends on a hardware-specific dirty format. Run exits carry the machine-independent reason plus a typed payload for MMIO, port I/O, hypercall or vector state. Architecture decoding may classify shutdown, reset, wait, cancellation and emulation failures, but malformed architectural syndromes are rejected rather than guessed.
        """#)

        DocText(#"""
        The §23.8 hot paths are fixed-cost evidence paths rather than queues that grow with runtime history. An x64 MMIO round trip's kernel half decodes the exact stopped MOV instruction, publishes one exit record and completes the serviced register; a kernel-handled x64 hypercall classifies the architectural trigger and answers the paravirtual operation without consulting prior exits. Scale benchmarks repeat both paths over hundreds of thousands of events and compare late batches with early batches, so long-running machines cannot accumulate hidden cost even though hosted tests cannot measure bare-metal entry latency itself.
        """#)
    }
}
