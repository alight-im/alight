import DocKit

/// DocKit conversion of `MM-168` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-168 — Resident-frame aging uses the frame slots themselves as intrusive nodes in 256 fixed access-age lists.", path: "tarwin/decisions/mm/mm-168-resident-frame-aging-uses-the-frame-slots-themselves-7b6bff69")
enum DecisionMM168ResidentFrameAgingUsesTheFrame7B6BFF69 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Resident-frame aging uses the frame slots themselves as intrusive nodes in 256 fixed access-age lists. Allocation links a frame when its reference count becomes nonzero, release unlinks it exactly when the count reaches zero, access relinks it at age 255, and each epoch halves ages while walking those lists. The epoch cost is the number of live resident frames, never provisioned free physical-memory capacity.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.6 requires periodic coldness aging, but the kernel must not scan memory merely because it exists. Age is already a UInt8, so 256 buckets are the exact domain; intrusive links reuse caller-owned frame metadata with no allocator.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1257, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
