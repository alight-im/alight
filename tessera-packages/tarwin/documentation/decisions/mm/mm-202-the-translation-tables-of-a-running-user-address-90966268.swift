import DocKit

/// DocKit conversion of `MM-202` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-202 — The translation tables of a running user address space are UserPageTable in TarwinMM…", path: "tarwin/decisions/mm/mm-202-the-translation-tables-of-a-running-user-address-90966268")
enum DecisionMM202TheTranslationTablesOfARunning90966268 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The translation tables of a running user address space are `UserPageTable` in `TarwinMM`: it publishes the page a fault resolved, removes a range, revokes write over a range, merges a proved extent into one large page and splits it again, over a `TranslationFormat` (entry encodings) and a `TranslationTableMemory` (table pages, entry loads and stores, invalidation) it is given. It holds no entry encoding and touches no memory itself.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 13.2 to 13.5 name the outcome of a fault and of an unmap but nothing joined them to an architecture's tables. `TarwinMM` depends on `kcore` alone (MM-194), so the encodings are in `tarwin-mm/ports` and the stores are the composition's, which routes them through the gated writer of section 25.2.1.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1711, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
