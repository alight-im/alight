import DocKit

/// Conceptual documentation for AMD-Vi device-table, command, event and
/// interrupt-remapping encodings in the x64 architecture port.
@DocPage(title: "x64 AMD-Vi device isolation", path: "tarwin/arch-x64/amdvi-isolation")
enum X64AmdViIsolationGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        AMD-Vi is the AMD half of the x64 device-isolation architecture. It has the same security purpose as Intel VT-d but not the same machine objects: device-table entries, host I/O page tables, PASID context tables, interrupt tables, command rings and event logs have AMD-specific encodings. Tarwin's x64 architecture package models those objects explicitly so device composition never has to guess bit layouts or treat an AMD unit as a lightly renamed VT-d unit.
        """#)

        DocText("Fail-closed device tables").docHeading(1).tocID("device-tables")

        DocText(#"""
        The dangerous architectural fact is that a disabled AMD-Vi unit, and in some forms an invalid device-table entry, can forward transactions rather than stop them. Absence is therefore never a safe representation of isolation. Tarwin's cold state is an explicitly blocked device-table entry: valid and translation-valid, but with no translation root and no device permission. Interrupt requests have their own blocked control word. A device becomes usable only after composition installs a complete domain binding and invalidates the blocked machine copy.
        """#)

        DocText(#"""
        The architecture serializers preserve that distinction. A host DMA binding carries a nonzero domain, an aligned nonzero host table root and independent device read and write permission in the first device-table word, while the second word carries domain and address-translation-cache control evidence. The complete device-table object is still four qwords: word two is validated interrupt ownership and word three is reserved zero in Tarwin's supported form. Exact comparison is deliberate: undefined bits are not decoration and cannot be ignored when deciding whether the machine object still belongs to the owner that wrote it.
        """#)

        DocText("Host translation entries").docHeading(1).tocID("host-translations")

        DocText(#"""
        Tarwin's narrow host I/O translation form is a three-level radix table of 4 KiB pages with a 39-bit input aperture. Links and leaves are separate architectural meanings. A link names the next table and accumulates permissions down the walk; a leaf names one frame and carries exactly the device's read or write authority. Device-write authority does not imply device-read authority, and neither has user or execute meaning.
        """#)

        DocText(#"""
        Detachment is represented by a nonzero not-present frame image. Zero means vacant; present means live. A detached frame is quarantined evidence that machine caches may still contain the translation. It cannot be reused until the exact invalidation chain has completed. This is why encoding helpers validate the complete written shape instead of classifying a qword by only its present bit.
        """#)

        DocText(#"""
        The architecture package also carries the narrow host-table builder for this form in caller-owned physically contiguous pinned memory. Insertion preflights the complete three-level walk and required table capacity before mutating anything, never aliases table pages, never maps the translation arena back to the device and refuses occupied or malformed cells. Detach writes only the leaf's quarantine image and answers the exact frame; clearing that slot requires the same frame again after invalidation evidence, so a retry or wrong-frame teardown cannot accidentally open another IOVA.
        """#)

        DocText("Shared-addressing bindings").docHeading(1).tocID("shared-addressing")

        DocText(#"""
        A shared-addressing device binding is architecturally different from a host DMA binding. It has no host table root of its own: the device table points at PASID context tables, requests without a PASID are routed to PASID zero and nonzero PASIDs select processor-format address spaces. AMD splits the context-table pointer across device-table qwords zero and one. The architecture serializer exposes the binding and reconstructs the root as one object, because publishing half of a split pointer would bind the device to memory that was never the proven table root.
        """#)

        DocText(#"""
        The binding is not complete without the rest of the device-table geometry. Its GLX field carries zero, one or two additional PASID-table levels rather than a Boolean, and device-table word two carries whether every selected PASID context is a four-level or five-level processor-format root. That word also carries interrupt-remapping ownership, so the architecture composes it only after validating the blocked or exact interrupt-table shape and proving that the paging-depth bits are not already occupied. Reserved GLX value three is malformed machine evidence, never a wider table format.
        """#)

        DocText(#"""
        PASID context tables themselves have the same ownership discipline as host DMA tables. A present link or guest-CR3 entry is exactly a nonzero aligned structure address with the valid bit; a detached context preserves that address with the valid bit clear as quarantine evidence. The walker decomposes a PASID into fixed nine-bit levels, preflights the complete path and table capacity before insertion, refuses a process root that aliases the table arena, never overwrites an occupied or malformed cell and requires the exact detached root again before the PASID becomes vacant. PASID zero is representable because it is the domain-owned DMA space of requests that carry no PASID.
        """#)

        DocText(#"""
        Shared-addressing capability is conjunctive machine evidence: PASID translation, PASID-zero routing, guest I/O translation support and a supported guest translation width must all be present; privilege confinement of the selected processor-format tables remains separate composition evidence. Page-request service additionally requires enhanced records because the legacy format cannot carry the nonzero PASID and permission facts Tarwin needs. Nothing in the architecture encoding treats those features as interchangeable bits in a feature bitmap.
        """#)

        DocText("Enhanced page requests become strict fault evidence").docHeading(1).tocID("page-requests")

        DocText(#"""
        Enhanced peripheral page requests are sixteen-byte event-log records, but they are not ordinary faults. A page-service record carries a device identifier, a twenty-bit PASID split across two discontiguous fields, a nine-bit page-request group index, the last-in-group indication, access facts, user or supervisor evidence and the faulting guest address. Tarwin decodes the wire record first and keeps its raw qwords so unsupported evidence is not erased by interpretation.
        """#)

        DocText(#"""
        Admission to shared virtual addressing is deliberately stricter than mere byte decoding. The record must be the enhanced page-service type, carry valid PASID and address evidence, have no reserved-format violation, contain no unknown flag bits, carry a page-aligned address, use a nonzero PASID inside intersected machine width and request at least one access. These rules do not grant memory access: they only prove that the record can be presented to process-fault service as the object it claims to be. Malformed records remain machine evidence and are never repaired into speculative faults.
        """#)

        DocText("Page responses complete groups exactly").docHeading(1).tocID("page-responses")

        DocText(#"""
        COMPLETE_PPR is architectural command-ring opcode seven. Its canonical Tarwin form correlates device, PASID and group index, carries the GN-form PASID-valid control and answers success, invalid request or response failure. Reserved command bits are part of the canonical shape and are rejected on decode: accepting a corrupted command as a completion would transfer ownership to a response the unit never meant to consume.
        """#)

        DocText(#"""
        The correlation rule is exact because the PCI page-request protocol answers a group, not an individual translation attempt. Any response status may complete the same group, while a different device, PASID or group index cannot. Process-fault service owns the decision to populate translations, reject a process access or abandon a dead binding; the architecture command records only the machine answer and never manufactures that policy.
        """#)

        DocText(#"""
        An INVALID_PPR_REQUEST event is separate evidence from the valid records in the PPR log. It preserves device, PASID and group correlation in enhanced-PPR positions but interprets its flag field with event meanings. A receive-format violation suppresses COMPLETE_PPR entirely. Otherwise the architecture can construct exactly the failure response hardware permits, correlating by PASID only when the event says PASID and guest-address evidence is valid and otherwise using the canonical GN-clear form with a zero PASID field.
        """#)

        DocText("Log cursors separate observation from machine ownership").docHeading(1).tocID("log-cursors")

        DocText(#"""
        Event and enhanced-PPR logs use byte-offset head and tail registers over fixed sixteen-byte records. Hardware owns tail production; software owns head consumption. Tarwin's log cursor validates every observed tail image for alignment and ring extent before changing state. It then distinguishes freshly observed pending records from records already consumed, so a repeated interrupt cannot make the same machine evidence move twice and a malformed register image cannot be laundered into progress.
        """#)

        DocText(#"""
        Consumption returns the exact byte offset that composition must publish to the head register. Copying or decoding the record is a caller responsibility before that step. If the MMIO publication fails after the cursor advanced, the unit owner cannot reconstruct the prior ownership state by software alone and must repair or reset the ring rather than silently consuming the record again. The cursor is therefore an exact ownership state machine, not a ring-memory driver and not an overwrite-erratum policy.
        """#)

        DocText("Overflow recovery is a separate exact transition").docHeading(1).tocID("overflow-recovery")

        DocText(#"""
        An overflowed event or enhanced-PPR log is evidence that hardware stopped production because software did not consume quickly enough. Restarting the control bit immediately would hide that ownership boundary. The unit owner first drains every validly observed record through the log cursor, publishes the final head and accounts for the fact that hardware may have been unable to produce later records. Only then may control-plane recovery begin.
        """#)

        DocText(#"""
        The recovery plan is fixed and validate-then-write. It requires overflow evidence with the log's running bit already clear, polls that stopped state again before mutation, writes and proves a control image with both logging and its interrupt disabled, acknowledges exactly the overflow W1C bit, proves that acknowledgement cleared, restores the interrupt while production is still off, proves that intermediate image, re-enables production with the original complete control image, proves it and polls the running bit. Restoring notification before production prevents a newly written record from arriving while its interrupt is still masked. Guest-APIC logging has no recovery case because it is outside Tarwin's supported unit profile.
        """#)

        DocText("Cold activation is an exact register program").docHeading(1).tocID("cold-activation")

        DocText(#"""
        AMD-Vi activation cannot be reduced to setting the unit-enable bit after writing a few base registers. The device table has its own architectural size encoding: low register bits zero through eight are the number of 4 KiB pages minus one, so the largest encodable table is exactly 2 MiB and covers all 65,536 requester identifiers. The architecture validates that encoding strictly, including reserved low and high address bits, and separately checks that the table covers the highest requester the unit can route. Ring bases remain the independent validated objects described above.
        """#)

        DocText(#"""
        A cold-start plan is admitted only before any register write. Firmware or a prior kernel must not still own the unit: unit enablement, command execution, event or page-request logging and guest translation are refusal evidence in the initial control image, and the corresponding running bits must also be absent from status. Device-table, command-ring, event-ring and enhanced-PPR memory extents must be pairwise disjoint because one pinned page cannot simultaneously be two machine objects. Feature evidence must cover mandatory INVALIDATE_IOMMU_ALL, conjunctive guest/PASID translation evidence when GTEn is selected, x2APIC interrupt entries when selected, enhanced page requests when that service is selected and EFR2's 2K interrupt-table mode before control mode one is used.
        """#)

        DocText(#"""
        The admitted plan is a fixed ordered write/readback/poll program. It programs and proves the device-table base; programs and proves each ring base before zeroing and proving that ring's head and tail; writes and proves the complete not-yet-unit-enabled control image; performs the separate unit-enable write and readback; then polls exactly the running bits required by the selected profile. The architecture package does not supply the MMIO primitive, timeout or quiescence policy. It does make skipping readback, enabling the unit early, silently sharing memory or treating a still-running firmware engine as adoptable state impossible inside the plan type.
        """#)

        DocText("Control and status images make enablement explicit").docHeading(1).tocID("control-status")

        DocText(#"""
        AMD-Vi enablement is not one bit. Event logging and interrupts, completion-wait interrupts, command execution, page-request logging, page-request interrupts, page-request translation, guest translation, guest-APIC-format interrupt entries, x2APIC interrupt control and enhanced page-request handling occupy distinct control bits. Tarwin's supported-profile control image clears the architectural bits it manages before rewriting them, preserves only narrow HyperTransport platform configuration and deliberately leaves unit enablement for the separate final write after tables and rings have been programmed. Unsupported dual-log, automatic-response, segmentation, virtual-IOMMU or must-be-zero state is rejected rather than silently preserved.
        """#)

        DocText(#"""
        Enhanced records require more than feature-register evidence: control bit 45 enables enhanced peripheral page-request handling. A composition that allocates an enhanced PPR log but never sets that control has not enabled the record format it expects. Status bits are similarly exact machine evidence. Interrupt and overflow indications are write-one-to-clear bits, while event, command and page-request running bits tell composition whether the logs it enabled are actually running; a stopped command buffer after enablement is failure evidence, not silence.
        """#)

        DocText("Command descriptors are evidence, not completion").docHeading(1).tocID("commands")

        DocText(#"""
        AMD-Vi invalidations are command-ring descriptors. The architecture surface validates their address, span, domain, device and PASID shapes: a host-page invalidation is page aligned, an intermediate device-cache span is naturally aligned, the whole-cache form is the architectural all-address image, ATS queue-depth evidence is carried explicitly rather than defaulted, and PASID commands preserve the split PASID fields exactly. Multi-bit fields are never clipped into a shape that would invalidate a different object.
        """#)

        DocText(#"""
        Enqueueing a descriptor is not evidence that anything was invalidated. Completion wait stores a value only after preceding commands have completed, and the unit owner must bind that value to the batch it issued. Its interrupt flag is distinct architectural evidence from the completion-wait interrupt enable in the control register. A timed-out or stopped ring leaves the outcome uncertain. The idempotent response is to keep quarantine in force and repeat the same invalidation batch after architectural recovery, not to release storage because memory writes succeeded.
        """#)

        DocText(#"""
        Command-ring production is the inverse ownership state machine of log consumption. Software owns tail and hardware owns head, while one nominal position must remain empty so full and empty do not alias. Tarwin's command cursor accepts only aligned in-range head observations, exposes no write position while full and advances tail only after the caller has written a complete descriptor. It returns the tail-register image composition must publish, but it does not perform MMIO. A failed tail publication after cursor advancement makes the executed prefix uncertain and belongs to the unit owner's recovery protocol, never to silent software rewind.
        """#)

        DocCode(#"""
        validate object transition -> write command descriptors -> publish tail
        completion wait writes token -> machine ownership returned -> retire quarantine
        """#, language: "text")

        DocText("Events distinguish device faults from integrity failure").docHeading(1).tocID("events")

        DocText(#"""
        The event log is machine evidence, not a stream of driver errors to be reinterpreted freely. Translation-fault records can describe a device outside its domain, an unassigned device, a blocked interrupt request or a fault through a PASID. Invalid-device-request and device-invalidation-timeout records name different behavioral failures. Unknown codes, impossible log offsets or reserved table bits in a kernel-written structure are integrity evidence and must not be laundered into an ordinary device fault.
        """#)

        DocText(#"""
        The architecture decoder keeps the raw first qword and fault address while extracting the behavioral facts: device identifier, PASID split fields, direction and whether the request was an interrupt. Policy lives above it. Device-composition code decides whether a group restarts, a process binding is suspect or the unit itself is no longer trusted; the architecture layer neither discards evidence nor fabricates certainty that the record does not contain.
        """#)

        DocText("Interrupt remapping names positions, not CPUs").docHeading(1).tocID("interrupt-remapping")

        DocText(#"""
        AMD-Vi interrupt isolation uses one table per device-table index. A device's message data names a position in that table; the vector and x2APIC destination live only inside the referenced 128-bit entry. Consequently the MSI-like message programmed into a device is not a direct x64 MSI encoding. It is an opaque position reference under the architectural interrupt-signalling prefix.
        """#)

        DocText(#"""
        The interrupt-table binding validates its power-of-two entry count and contiguous physical extent. Legacy geometry admits at most 512 positions. Extended-feature register two may enumerate the architectural 2K form; composition must also select control-field value one before using it. In that mode the message address carries the architectural destination-mode bit even though the referenced remapping entry still owns actual destination behavior, and positions may use eleven data bits. A multi-message MSI run must start aligned to its power-of-two count because the device replaces low data bits with its message number. MSI-X and direct pin attachments use one position each.
        """#)

        DocText(#"""
        Interrupt entries are encoded as valid fixed physical x2APIC targets. Any other control shape is rejected on decode. Production replacement of a live entry requires one architectural sixteen-byte atomic store; the serialization helper is appropriate for initially vacant memory or for a composition whose memory primitive separately supplies that exact atomicity. Split word publication would allow the unit to observe one old and one new qword.
        """#)

        DocText("Machine evidence and ownership boundaries").docHeading(1).tocID("evidence")

        DocText(#"""
        Feature-register decoding is evidence admission, not capability aspiration. All-ones or malformed multi-bit depth fields are invalid, and a shared-addressing unit may not enumerate a PASID width beyond the architectural twenty-bit wire format. INVALIDATE_IOMMU_ALL is mandatory in the supported machine profile. Shared-addressing capability requires PASID translation, PASID-zero routing, guest privilege protection and suitable walk-depth evidence together; enhanced page-request service additionally requires the enhanced record format. The admission predicate separately requires that the selected GLX shape can represent the requested PASID width, that the unit enumerates at least that shape and that its GATS evidence covers the selected four-level or five-level processor-format depth. EFR2 supplies a separate interrupt-table scale fact, with reserved field values rejected rather than widened. Intersecting machine-wide evidence narrows PASID width but refuses differing table shapes rather than inventing a hybrid format neither unit reported.
        """#)

        DocText(#"""
        Host tests prove serializer round trips, complete GLX and guest-paging-depth placement, refusal before mutation, malformed-evidence rejection, ring offset behavior, PASID splitting across all architectural table depths, exact entry ownership, quarantined context retirement, constant-cost context operations across a populated table, EFR2 interrupt-table scale admission, exact 2K control/message selection, aligned interrupt-message runs, strict device-table size encoding, disjoint cold-start memory admission and exact activation operation order. They do not prove hardware execution. QEMU or physical-machine probes remain separate evidence layers. Unit discovery through ACPI IVRS, memory pinning, MMIO execution of the validated activation program, command completion recovery, PASID policy, process-root pinning, device-group recovery and page-request service belong to device composition and are intentionally outside these architectural serializers.
        """#)
    }
}
