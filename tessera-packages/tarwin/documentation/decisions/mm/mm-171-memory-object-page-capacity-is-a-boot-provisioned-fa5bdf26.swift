import DocKit

/// DocKit conversion of `MM-171` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-171 — Memory-object page capacity is a boot-provisioned ceiling only up to the §32 byte-size…", path: "tarwin/decisions/mm/mm-171-memory-object-page-capacity-is-a-boot-provisioned-fa5bdf26")
enum DecisionMM171MemoryObjectPageCapacityIsAFA5BDF26 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Memory-object page capacity is a boot-provisioned ceiling only up to the §32 byte-size limit: 2^34 pages at 4 KiB and 2^32 pages at 16 KiB. Capacities beyond those limits are invalid configurations, while smaller capacities are ordinary fixed-storage resource exhaustion. Entry and backing storage arithmetic is overflow-checked before exact capacity comparison.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §32 fixes memory-object size at 2^46 bytes but does not prescribe the host-test or boot storage representation. The previous small fixed-test ceiling made capacities that are legal under the byte limit unreachable even when a composition supplied exact storage; making the spec limit the only policy ceiling keeps resource capacity explicit without pretending fixed provisioning can exceed the architecture-independent byte bound. Overflow checking is required because an overflowing multiplication would make an undersized backing look exact.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1501, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
