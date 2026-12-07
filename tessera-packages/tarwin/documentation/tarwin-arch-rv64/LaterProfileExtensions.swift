import DocKit

/// Later rv64 profile extensions implemented as explicit architecture
/// surfaces: Svrsw60t59b software PTE bits and Ssqosid quality-of-service
/// identifiers.
@DocPage(title: "rv64 later profile extensions", path: "tarwin/arch/rv64/later-profile-extensions")
enum TarwinArchRv64LaterProfileExtensions {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The rv64 mandatory closure is only the floor. Tarwin also implements later profile extensions when they change architectural evidence the kernel owns. Two such surfaces are explicit in this package: Svrsw60t59b, which makes PTE bits 60:59 available to supervisor software, and Ssqosid, which gives the hart resource-control and monitoring identifiers through the `srmcfg` CSR. Neither is inferred from a profile name. Each is admitted as independent machine-wide evidence under Tarwin §5.1.
        """#)

        DocText("Svrsw60t59b software PTE bits").docHeading(1).tocID("svrsw60t59b")

        DocText(#"""
        Without Svrsw60t59b, nonzero bits 60:59 are malformed translation evidence: a first-stage walker raises a page fault and a G-stage walker raises a guest-page fault. With the extension those bits are reserved for supervisor software and ignored by hardware. The package therefore has two exact validation states rather than a permissive encoding: metadata may be present only when the intersected feature set contains the extension on every online hart, and bits 58:54 remain reserved zero in every state.
        """#)

        DocText(#"""
        `RvExtendedPTEMetadata` is a two-bit architectural payload, not a policy type. Memory management, migration, guest-memory accounting or debugging owners must assign meaning in one composition contract. The architecture layer guarantees that a write replaces only PTE bits 60:59, preserves every frame, permission, accessed/dirty, low-software, PBMT and NAPOT bit, and refuses even a nominal clear write when the machine lacks the extension. That refusal matters: silently accepting a clear write would hide the fact that no metadata ownership exists.
        """#)

        DocText(#"""
        Tarwin uses the extension only in leaf entries. Branch entries remain zero in these bits even though the architecture would ignore them there. This is a deliberate ownership boundary, not a claim about hardware: leaf metadata dies with the leaf, while branch metadata could outlive the child population that gave it meaning. The stage-one `rvEntryKind` and G-stage `rv64GuestEntryKind` validators take explicit machine evidence. `RvUserTranslation` stores that machine-wide evidence at construction and `Rv64GuestTranslationCapabilities` carries it into every structural G-stage validation, so insertion of ordinary or dirty-tracked metadata leaves is impossible on a machine without the extension. `rvLiveEdit` and `rv64GuestLiveEdit` use the same evidence so a metadata-only change is classified as an in-place software-state update and never as a frame, memory-type or NAPOT translation change.
        """#)

        DocText("Ssqosid quality-of-service identifiers").docHeading(1).tocID("ssqosid")

        DocText(#"""
        Ssqosid introduces `srmcfg`, CSR `0x181`. In the RV64 image RCID occupies bits 11:0 and MCID occupies bits 27:16; every other bit is WPRI. RCID is the resource-allocation identity and MCID is the monitoring-counter identity. The package models them as separate fields because transposition is a resource-accounting fault, not an equivalent representation. A decoded register with any nonzero WPRI bit is malformed machine or virtualization evidence and is rejected rather than masked.
        """#)

        DocText(#"""
        Both architectural fields are WARL. The extension supplies no portable width-discovery CSR, so the package does not invent one. Composition supplies machine-wide width evidence as `RvQualityOfServiceCapabilities`, where zero bits means the field accepts only zero. Programming is valid only when three independent proofs are present: the identifier fits those widths, Ssqosid is common to every online hart and firmware delegates supervisor access. The last proof is essential because `mstateen0.SRMCFG` can make the same instruction an illegal or virtual-instruction trap.
        """#)

        DocText(#"""
        `RvQualityOfServiceThreadContext` separates the two attribution points of a kernel/user round trip. Kernel execution uses the composition's kernel identity; the hart is switched to the thread identity immediately before user restoration. The comparison that decides whether the CSR must be written is exact and constant-time, so context-switch cost does not grow with the number of resource classes, monitoring counters or prior threads. Assembly exports one read and one write primitive for the numeric CSR; they deliberately do not retry WARL failure or infer access permission.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Host tests prove the portable contracts exhaustively at their architectural boundaries: all four extended metadata values round-trip without disturbing any other PTE bit; both stage-one and G-stage validators fail closed without machine-wide evidence and admit leaf metadata with it; metadata-only live edits keep translation identity unchanged; QoS identifiers round-trip across a cross-product scan, every WPRI class is rejected, independent WARL widths are enforced and exact readback is required. The QoS scale test additionally checks a thousand-class population while each switch decision remains a fixed comparison rather than a scan.
        """#)

        DocText(#"""
        No bare-metal QoS execution claim is made here. A probe requires firmware and hardware that expose Ssqosid to supervisor mode; QEMU configurations without the extension are missing harness evidence, never pass evidence. Svrsw60t59b is different because hardware architecturally ignores the bits once admission is correct: the behavioral requirement is exact validation and preservation in the page-table state machine, which the host tests exercise directly. Composition still owns assigning meanings to metadata values and QoS classes, enumerating platform WARL widths and wiring those contexts into the scheduler.
        """#)
    }
}
