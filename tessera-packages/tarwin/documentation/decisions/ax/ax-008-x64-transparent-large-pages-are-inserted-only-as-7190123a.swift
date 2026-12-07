import DocKit

/// DocKit conversion of `AX-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-008 — x64 transparent large pages are inserted only as naturally aligned 2 MiB PD leaves or 1…", path: "tarwin/decisions/ax/ax-008-x64-transparent-large-pages-are-inserted-only-as-7190123a")
enum DecisionAX008X64TransparentLargePagesAreInserted7190123A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 transparent large pages are inserted only as naturally aligned 2 MiB PD leaves or 1 GiB PDPT leaves with PS set. Their cache policy uses the large-leaf PAT position at bit 12 with PCD/PWT unchanged, and insertion refuses any existing table or leaf in the target slot rather than splitting or replacing it implicitly. Finished roots carry the machine physical-address width into CR3 encoding.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.2 names exactly 2 MiB and 1 GiB x64 large pages but does not restate the x86 encoding. Bit 7 is PAT in a 4 KiB leaf yet PS in a large leaf, so reusing the small-page PAT layout would corrupt the encoding; bit 12 is the architectural large-leaf PAT bit. Fail-closed insertion keeps the memory composition's split/merge and ownership evidence explicit instead of hiding a break-before-make sequence in the architecture serializer.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1324, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
