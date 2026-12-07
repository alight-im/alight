import DocKit

/// DocKit conversion of `MM-084` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-084 — Memory.reserve searches for the requested length at aligned candidate addresses…", path: "tarwin/decisions/mm/mm-084-memory-reserve-searches-for-the-requested-length-at-d75f3bbd")
enum DecisionMM084MemoryReserveSearchesForTheRequestedD75F3BBD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Memory.reserve` searches for the requested length at aligned candidate addresses, including exact-size gaps, rather than demanding a larger alignment-padded free span. Guarded first-fit aligns the mapping base and checks both guard extents.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.3 requires an aligned reservation of the requested length, not extra free space. Aligning each candidate after a collision preserves valid narrow gaps without weakening guard or overflow checks.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 804, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
