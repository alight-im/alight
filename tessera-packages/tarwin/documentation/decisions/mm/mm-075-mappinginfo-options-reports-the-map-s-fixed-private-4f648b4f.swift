import DocKit

/// DocKit conversion of `MM-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-075 — MappingInfo.options reports the map's Fixed, Private and advisory HugePages flags.", path: "tarwin/decisions/mm/mm-075-mappinginfo-options-reports-the-map-s-fixed-private-4f648b4f")
enum DecisionMM075MappinginfoOptionsReportsTheMapS4F648B4F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `MappingInfo.options` reports the map's Fixed, Private and advisory HugePages flags. GuardBelow and GuardAbove describe guards still attached to that mapping fragment; splitting preserves each guard only on its original outer edge. Reserved-only ranges report zero options.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §6.2 exposes mapping options but does not describe them after a partial unmap or protection split. Preserving mapping origin and reporting live edge guards makes each returned fragment truthful without inventing guards at new interior boundaries.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 795, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
