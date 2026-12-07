import DocKit

/// DocKit conversion of `MM-207` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-207 — An rv64 leaf carries a memory-type override only where the harts have Svpbmt, and…", path: "tarwin/decisions/mm/mm-207-an-rv64-leaf-carries-a-memory-type-override-8fbbdeaf")
enum DecisionMM207AnRv64LeafCarriesAMemory8FBBDEAF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An rv64 leaf carries a memory-type override only where the harts have Svpbmt, and device and uncached memory read back from an x64 leaf, and write-combining and uncached from an rv64 leaf, as one policy.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Without Svpbmt the bits are reserved and the platform's attributes for the physical range are the memory type. Where two policies are one memory type on an architecture the entry cannot tell them apart, and `publish` compares encodings, not policies.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1716, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
