import DocKit

/// Conceptual documentation for x64 VT-d device-context publication and
/// translation invalidation ownership.
@DocPage(title: "x64 VT-d device isolation", path: "tarwin/arch-x64/vtd-isolation")
enum X64VtdIsolationGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Intel VT-d isolation is a chain of exact machine objects. Firmware scope evidence says which unit owns a requester, a root entry names the context table of that requester's bus, a context entry names one domain's second-level translation root, and the unit's invalidation machinery retires cached copies when those objects change. Tarwin's x64 port keeps those objects separate because each has a different owner and a different failure boundary.
        """#)

        DocText("Device contexts").docHeading(1).tocID("device-contexts")

        DocText(#"""
        A source identifier is the architectural bus/device/function word. The low byte is the index in one context table, while the bus selects the root-table entry that names that table. The architecture serializers write exactly one 16-byte root or context entry and never treat adjacent entries as collateral storage. A zero entry is absent. Any other image with reserved bits, an impossible host physical address, a domain outside the unit's width or an unsupported encoding is malformed evidence, not a variation to be adopted.
        """#)

        DocText(#"""
        The context entry carries the complete ownership facts of an isolation domain: translation-root page, translation type, adjusted guest-address width, domain number and fault-processing control. Tarwin's ordinary profile uses the multi-level second-level translation form. Pass-through and device-IOTLB forms can be decoded because they exist architecturally, but decoding is not authorization: weakening device isolation is composition policy subject to the security boundary, not something the serializer smuggles into a valid bit pattern.
        """#)

        DocText(#"""
        A present context entry is never represented as a single casual memory store in the architecture contract. The complete non-present image carries every ownership field first, the present bit is published only after the required memory-ordering evidence, and cached machine state is invalidated according to the exact transition. The port exposes the inactive qword image and the final present image separately so composition cannot accidentally make the first store look complete.
        """#)

        DocText("Translation roots").docHeading(1).tocID("translation-roots")

        DocText(#"""
        The legacy second-level root is a four-level radix table of 4 KiB pages. Insertions preflight the complete walk before mutating anything, use device read/write permissions without user or execute meanings, refuse mappings of the translation arena itself and keep empty intermediate tables allocated for the domain's lifetime. Retirement answers the exact leaf that was removed. That answer is what binds table retirement to the frame owner's pin release; without it a composition could release the wrong frame after a malformed walk or a mapping that was never present.
        """#)

        DocText(#"""
        An IOVA aperture is firmware evidence, not a convenient power of two invented by software. Insertions remain inside it and never include address zero. The context entry's adjusted guest-address-width field is a separate architectural encoding: the builder's four-level form uses the 48-bit encoding even when the exposed aperture is narrower. Keeping those widths distinct prevents a small aperture from silently changing the table format.
        """#)

        DocText("Cold translation activation").docHeading(1).tocID("cold-translation-activation")

        DocText(#"""
        Programming root and context memory does not make a unit translate. The legacy unit must receive the root-table pointer in RTADDR, complete the asynchronous set-root-table transition and only then receive translation enable. Tarwin treats a nonzero root-table transition or enabled translation state at admission as foreign machine ownership and refuses to adopt it. Boot composition owns the bounded polling and terminal failure policy; the architecture surface names the exact register operations and ordered evidence states so a store cannot be mistaken for completion.
        """#)

        DocText(#"""
        The root pointer is validated as one complete pinned table inside host-address-width evidence before publication, then proved by readback before the command. GCMD composition preserves persistent control state while dropping completed one-shot requests, exactly as the interrupt-remapping command path does. This ordering is part of isolation: enabling translation before the unit has accepted the table can expose requesters through stale or absent context state.
        """#)

        DocText("Invalidation is part of the object transition").docHeading(1).tocID("invalidation")

        DocText(#"""
        Clearing or replacing memory in a context or translation table does not by itself change what a remapping unit may use. The unit can hold context-cache and IOTLB entries copied earlier. Register-based invalidation is exact where the unit implements it; queued invalidation is required on units where that is the invalidation interface. Tarwin therefore models both architectural forms rather than treating queued invalidation as merely a different transport for a register write.
        """#)

        DocText(#"""
        Context-cache invalidation names a global, domain-selective or device-selective scope. Device-selective invalidation carries the source identifier and an optional function mask; Tarwin requires masked low function bits to be zero in the source operand so one coverage shape has one canonical spelling. IOTLB invalidation likewise distinguishes global, domain-selective and page-selective forms. Page-selective coverage is aligned to its mask and remains inside the legacy aperture rather than clipping coverage that would cross it.
        """#)

        DocText(#"""
        A completed invalidation is proven by a wait descriptor ordered after the invalidation descriptors. The wait token's status write is the evidence boundary. Until then, ownership has not transferred back to software and the frame or context storage cannot be reused. Register sequencing and queue publication are machine operations with failure evidence, so a green memory write is never enough.
        """#)

        DocText("Queue ownership").docHeading(1).tocID("queue-ownership")

        DocText(#"""
        VT-d head and tail registers are byte offsets into a circular descriptor ring. Hardware interprets equal head and tail as empty, which means the final nominal ring slot cannot be used: filling it would make a full ring indistinguishable from an empty one. The x64 queue cursor enforces that invariant in fixed storage. Reservations may wrap the physical end and may be accumulated across several batches, but nothing becomes visible to hardware until composition publishes the exact tail byte offset.
        """#)

        DocText(#"""
        Consuming a head register is validated as machine evidence. Misaligned bytes, an out-of-capacity index or a head inconsistent with committed work refuses to advance software state. Once hardware drains committed work, positions can be reused; reservations that were never committed can be discarded because hardware never received their tail. Committed descriptors can never be withdrawn.
        """#)

        DocCode(#"""
        reserve descriptors -> write complete descriptor memory -> commit IQT
        hardware consumes -> wait status write proves completion -> reuse storage
        """#, language: "text")

        DocText("Evidence boundaries").docHeading(1).tocID("evidence-boundaries")

        DocText(#"""
        Host tests prove encoding round trips, refusal before mutation, canonical coverage, queue wrap order, full-ring exclusion and continuous-use boundedness. They do not prove that a remapping unit interprets the machine objects correctly. QEMU q35 evidence can cover real VT-d interrupt remapping and programmed unit behavior where the model implements it; physical IOMMU acceptance remains separate. ACPI DMAR discovery, domain allocation, requester quiescence, fault reporting and device assignment policy are deliberately outside the architecture serializers.
        """#)

        DocText(#"""
        The important behavioral rule is that failure is non-mutating wherever validation can happen before machine access. A malformed root, context, IOVA, domain or queue index changes no table cell and advances no ring cursor. Once a machine transition has been issued, the outcome must carry enough evidence for boot or device composition to treat partial publication as terminal rather than guessing a rollback.
        """#)
    }
}
