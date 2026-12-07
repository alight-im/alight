import DocKit

/// DocKit conversion of `ST-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-075 — The independent TRFS reader treats overlapping reserved extents, and an authenticated…", path: "tarwin/decisions/st/st-075-the-independent-trfs-reader-treats-overlapping-reserved-ed26df9d")
enum DecisionST075TheIndependentTrfsReaderTreatsOverlappingED26DF9D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The independent TRFS reader treats overlapping reserved extents, and an authenticated metadata, index, link or file-page sector inside any reserved extent, as damage. The check runs after both chain authentication and index-tree authentication because internal index nodes are reached only by the tree walk.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A reservation takes unused sectors and version 1 never recycles one, so no committed snapshot reference can legitimately name those sectors; overlap would give two files rewrite authority over the same bytes, which TRFS.md reserves to one file.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2560, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
