import DocKit

/// DocKit conversion of `MM-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-002 — Memory.map dynamic placement accepts an already randomized, page-aligned candidate from…", path: "tarwin/decisions/mm/mm-002-memory-map-dynamic-placement-accepts-an-already-randomized-fb9ee8fc")
enum DecisionMM002MemoryMapDynamicPlacementAcceptsAnFB9EE8FC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Memory.map` dynamic placement accepts an already randomized, page-aligned candidate from the caller; fixed mappings must be whole mappings inside an existing reservation, and unmap is whole-mapping only.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec requires randomization and fixed-map reservation but does not specify partial unmap. Whole operations avoid hidden split state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 591, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
