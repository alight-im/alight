import DocKit

/// DocKit conversion of `RC-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-018 — Swap transfer is transactional at the compressed-block and slot level…", path: "tarwin/decisions/rc/rc-018-swap-transfer-is-transactional-at-the-compressed-block-4382cc77")
enum DecisionRC018SwapTransferIsTransactionalAtThe4382CC77 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Swap transfer is transactional at the compressed-block and slot level (`publishCompressedPageToSwap`, `restoreSwappedFrame`): fixed-stride file windows expose a whole stride for writing but exactly the compressed byte count for authenticated reading; a compressed block is encrypted and published before owners are retargeted, publication evidence carries the ledger nonce because slots recycle, a failed publication leaves compression as the only copy, and read-back authenticates and decrypts before decompression but never retires the slot until the restored frame is installed. Logical bytes include the page's memory tags.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        tarwin-mm implements the cryptographic frame primitive but not the ordering that prevents a page from having no copy or trailing stride bytes from entering authentication. The transaction ordering follows section 13.7's per-boot encrypted swap and sections 13.5/13.11's fault and tag requirements; keeping it in reclaim prevents each composition from improvising a different lifetime. Tests: `SwapTransferTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2991, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
