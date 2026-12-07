import DocKit

/// DocKit conversion of `ST-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-027 — Block zone operations are ordered by their target byte range, not as device-wide barriers.", path: "tarwin/decisions/st/st-027-block-zone-operations-are-ordered-by-their-target-287f990b")
enum DecisionST027BlockZoneOperationsAreOrderedBy287F990B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Block zone operations are ordered by their target byte range, not as device-wide barriers. A zone command conflicts with overlapping data or zone commands in either direction, while commands in disjoint zones may be in flight together. Flush remains the only device-wide ordering barrier in the block scheduler.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §20.1 names zone operations but does not give them flush semantics; the wire operation already names exactly one whole zone. Range-local ordering preserves the dependency needed by open/reset/finish/close and overlapping I/O without making throughput collapse as the number of independent zones grows.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1385, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
