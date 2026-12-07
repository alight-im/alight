import DocKit

/// DocKit conversion of `MM-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-003 — Initial file readahead is conservative and bounded at 32 pages: sequential 8/6/4/2…", path: "tarwin/decisions/mm/mm-003-initial-file-readahead-is-conservative-and-bounded-at-18827471")
enum DecisionMM003InitialFileReadaheadIsConservativeAnd18827471 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Initial file readahead is conservative and bounded at 32 pages: sequential 8/6/4/2 pages by QoS (user-interactive, user-initiated, utility, background), strided at most 4, random zero, always below the reserve floor.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.5 requires sizing by access pattern and QoS but gives no table. Conservative bounds avoid memory-pressure amplification.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 592, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
