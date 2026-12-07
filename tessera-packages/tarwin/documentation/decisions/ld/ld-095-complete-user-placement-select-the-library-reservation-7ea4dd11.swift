import DocKit

/// DocKit conversion of `LD-095` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-095 — Complete user placement: select the library reservation from remaining space, bind the…", path: "tarwin/decisions/ld/ld-095-complete-user-placement-select-the-library-reservation-7ea4dd11")
enum DecisionLD095CompleteUserPlacementSelectTheLibrary7EA4DD11 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Complete user placement: select the library reservation from remaining space, bind the slot RVA, and account for process and library reservations plus the library code range.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The prior placement ignored the library reservation layout, allowing overlapping or unplaced library images.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1226, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
