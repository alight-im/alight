import DocKit

/// DocKit conversion of `RC-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-006 — A new compressed page stores into the active segment with the least free space that…", path: "tarwin/decisions/rc/rc-006-a-new-compressed-page-stores-into-the-active-5e4ecd89")
enum DecisionRC006ANewCompressedPageStoresInto5E4ECD89 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A new compressed page stores into the active segment with the least free space that still fits it — best-fit, ties toward the lowest index — so small pages pack into nearly-full segments, whole segments stay available for large pages, and the hot end of the pool stays compact. The scan is over the directory's records, tens of segments at every machine size, never memory.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.6 does not say how pages are placed in the pool. First-fit would fragment large-page capacity into small-page holes; worst-fit would keep every segment half-empty and defeat compaction.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2944, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
