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
        The architecture serializers preserve that distinction. A host DMA binding carries a nonzero domain, an aligned nonzero host table root and independent device read and write permission in the first device-table word, while the second word carries domain and address-translation-cache control evidence. Exact comparison is deliberate: undefined bits are not decoration and cannot be ignored when deciding whether the machine object still belongs to the owner that wrote it.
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
        A shared-addressing device binding is architecturally different from a host DMA binding. It has no host table root of its own: the device table points at PASID context tables, requests without a PASID are routed to PASID zero and nonzero PASIDs select processor-format address spaces. AMD splits the context-table pointer across both device-table qwords. The architecture serializer exposes the binding and reconstructs the root as one object, because publishing half of a split pointer would bind the device to memory that was never the proven table root.
        """#)

        DocText(#"""
        Shared-addressing capability is conjunctive machine evidence: PASID translation, PASID-zero routing, guest I/O translation support and a supported guest translation width must all be present; privilege confinement of the selected processor-format tables remains separate composition evidence. Page-request service additionally requires enhanced records because the legacy format cannot carry the nonzero PASID and permission facts Tarwin needs. Nothing in the architecture encoding treats those features as interchangeable bits in a feature bitmap.
        """#)

        DocText("Command descriptors are evidence, not completion").docHeading(1).tocID("commands")

        DocText(#"""
        AMD-Vi invalidations are command-ring descriptors. The architecture surface validates their address, span, domain, device and PASID shapes: a host-page invalidation is page aligned, an intermediate device-cache span is naturally aligned, the whole-cache form is the architectural all-address image, ATS queue-depth evidence is carried explicitly rather than defaulted, and PASID commands preserve the split PASID fields exactly. Multi-bit fields are never clipped into a shape that would invalidate a different object.
        """#)

        DocText(#"""
        Enqueueing a descriptor is not evidence that anything was invalidated. Completion wait stores a value only after preceding commands have completed, and the unit owner must bind that value to the batch it issued. A timed-out or stopped ring leaves the outcome uncertain. The idempotent response is to keep quarantine in force and repeat the same invalidation batch after architectural recovery, not to release storage because memory writes succeeded.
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
        The interrupt-table binding validates its power-of-two entry count and contiguous physical extent. Positions are limited to at most 512 because nearby message-data bits carry the architectural interrupt-kind field. A multi-message MSI run must start aligned to its power-of-two count because the device replaces low data bits with its message number. MSI-X and direct pin attachments use one position each.
        """#)

        DocText(#"""
        Interrupt entries are encoded as valid fixed physical x2APIC targets. Any other control shape is rejected on decode. Production replacement of a live entry requires one architectural sixteen-byte atomic store; the serialization helper is appropriate for initially vacant memory or for a composition whose memory primitive separately supplies that exact atomicity. Split word publication would allow the unit to observe one old and one new qword.
        """#)

        DocText("Machine evidence and ownership boundaries").docHeading(1).tocID("evidence")

        DocText(#"""
        Feature-register decoding is evidence admission, not capability aspiration. All-ones or malformed multi-bit depth fields are invalid. INVALIDATE_IOMMU_ALL is mandatory in the supported machine profile. Shared-addressing capability requires PASID translation, PASID-zero routing, guest privilege protection and suitable walk-depth evidence together; enhanced page-request service additionally requires the enhanced record format. Intersecting machine-wide evidence narrows PASID width but refuses differing table shapes rather than inventing a hybrid format neither unit reported.
        """#)

        DocText(#"""
        Host tests prove serializer round trips, refusal before mutation, malformed-evidence rejection, ring offset behavior, PASID splitting, exact entry ownership and aligned interrupt-message runs. They do not prove hardware execution. QEMU or physical-machine probes remain separate evidence layers. Unit discovery through ACPI IVRS, memory ownership, command-ring execution, PASID policy, device-group recovery and page-request service belong to device composition and are intentionally outside these architectural serializers.
        """#)
    }
}
