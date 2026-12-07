import DocKit

/// DocKit conversion of `MM-134` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-134 — Small-allocator slab ownership and zone lookup are indexed in the fixed slab metadata.", path: "tarwin/decisions/mm/mm-134-small-allocator-slab-ownership-and-zone-lookup-are-b24d6389")
enum DecisionMM134SmallAllocatorSlabOwnershipAndZoneB24D6389 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Small-allocator slab ownership and zone lookup are indexed in the fixed slab metadata. Provisioned extents are appended in increasing non-overlapping address order, so pointer ownership uses binary search; type/size lookup uses an insert-only AVL tree whose links live in the slab records, with one representative per exact type/size key and a same-key chain for duplicate zones. Neither lookup scans unrelated slab metadata.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 14.2 requires type-isolated zones and §14.4 makes allocation and free hot entry points, while Tarwin's performance rule forbids costs proportional to unrelated provisioned zones. §8.2 forbids implicit kernel allocation, so the index must live in fixed arena/slab metadata rather than a dynamically allocated side table.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1065, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
