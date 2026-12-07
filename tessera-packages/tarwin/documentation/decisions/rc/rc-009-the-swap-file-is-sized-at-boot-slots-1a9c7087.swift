import DocKit

/// DocKit conversion of `RC-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-009 — The swap file is sized at boot: slots for one compressed frame per two pages of RAM…", path: "tarwin/decisions/rc/rc-009-the-swap-file-is-sized-at-boot-slots-1a9c7087")
enum DecisionRC009TheSwapFileIsSizedAt1A9C7087 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The swap file is sized at boot: slots for one compressed frame per two pages of RAM initially, one per page as the ceiling; machines under 16 pages get one per page from the start (`swapFileSizing`). The file grows when free slots fall below one eighth of the total, doubling, never past the ceiling (`swapGrowthTarget`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Compressed memory exists because RAM does not suffice, so a machine under real pressure needs slot space on the order of its memory. Compressed frames average well under half a page, so the pool of a machine wholly converted to cold memory fits the initial file; the ceiling admits the ratios where it does not. Growing below an eighth of slack means write-out never stalls mid-pass waiting for the TRFS pager to extend the file.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2947, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
