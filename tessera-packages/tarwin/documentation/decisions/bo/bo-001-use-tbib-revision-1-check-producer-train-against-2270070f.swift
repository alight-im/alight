import DocKit

/// DocKit conversion of `BO-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-001 — Use TBIB revision 1; check producer train against the approved 52-train history.", path: "tarwin/decisions/bo/bo-001-use-tbib-revision-1-check-producer-train-against-2270070f")
enum DecisionBO001UseTbibRevision1CheckProducer2270070F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Use TBIB revision 1; check producer train against the approved 52-train history. Validate the entire sorted, disjoint map and reserved fields before consuming it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A valid prefix does not make the rest of the handoff trustworthy. See [boot decisions](../tarwin-boot/decisions.md).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 267, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
