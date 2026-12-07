import DocKit

/// DocKit conversion of `MM-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-014 — Physical memory objects are backed only by pages marked in a boot-frozen…", path: "tarwin/decisions/mm/mm-014-physical-memory-objects-are-backed-only-by-pages-0350f8f8")
enum DecisionMM014PhysicalMemoryObjectsAreBackedOnly0350F8F8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Physical memory objects are backed only by pages marked in a boot-frozen physical-memory bitmap, disjoint from the contiguous reserve. A physical object owns its marked extent exclusively, is resident at creation, has fixed shape, and destroying it never zeroes the backing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.3 says physical objects are device memory or reserved RAM, not page-allocator memory. The host model needs an explicit boundary for those pages; fixed residency and shape follow because device memory cannot be demand-zeroed, copy-on-written, decommitted or resized.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 605, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
