import DocKit

/// DocKit conversion of `MM-128` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-128 — Transparent large-page promotion requires resident frames to form an extent that is…", path: "tarwin/decisions/mm/mm-128-transparent-large-page-promotion-requires-resident-frames-c77c2f25")
enum DecisionMM128TransparentLargePagePromotionRequiresResidentC77C2F25 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Transparent large-page promotion requires resident frames to form an extent that is both consecutive and aligned to the large-page size; a consecutive but misaligned run keeps base-page translations. Copy-on-write frames remain eligible because they are resident now.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.2 requires transparent use of the architecture large-page sizes, and every listed large translation covers a naturally aligned physical extent. Consecutiveness alone can describe frames crossing that boundary, which no single large translation can represent; failing closed preserves correct base translations without changing memory contents.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1059, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
