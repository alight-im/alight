import DocKit

/// DocKit conversion of `TS-098` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-098 — Each queue counts its residents by effective class, updated wherever the effective class can change.", path: "tarwin/decisions/ts/ts-098-each-queue-counts-its-residents-by-effective-class-a641bc82")
enum DecisionTS098EachQueueCountsItsResidentsByA641BC82 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Each queue counts its residents by effective class, updated wherever the effective class can change. The idle governor reads the class mix through `forEachResidentClass`, and work-interval frequency demand asks each cluster CPU's identity index about each demanding member instead of walking residents.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Both ran on idle entry or a frequency update and walked every resident thread; their cost now follows the seven classes and the interval's membership.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1609, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
