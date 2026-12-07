import DocKit

/// DocKit conversion of `MM-120` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-120 — The critical memory-pressure boundary is inclusive: jetsam termination or panic starts…", path: "tarwin/decisions/mm/mm-120-the-critical-memory-pressure-boundary-is-inclusive-jetsam-5a86dc27")
enum DecisionMM120TheCriticalMemoryPressureBoundaryIs5A86DC27 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The critical memory-pressure boundary is inclusive: jetsam termination or panic starts when free memory is less than or equal to the critical threshold.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.10 requires reclamation to keep free memory above the critical threshold. Equality is not above the threshold, so treating it as safe would leave the system exactly at the critical line without taking the mandated jetsam action.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 853, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
