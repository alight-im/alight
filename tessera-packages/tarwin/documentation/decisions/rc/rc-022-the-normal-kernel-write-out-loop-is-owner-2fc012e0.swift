import DocKit

/// DocKit conversion of `RC-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-022 — The normal kernel write-out loop is owner-aware (executeObjectSwapBatch): it batches…", path: "tarwin/decisions/rc/rc-022-the-normal-kernel-write-out-loop-is-owner-2fc012e0")
enum DecisionRC022TheNormalKernelWriteOutLoop2FC012E0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The normal kernel write-out loop is owner-aware (`executeObjectSwapBatch`): it batches tarwin-mm's complete compressed-to-swap conversion, not the pool-side publication split. A successful conversion removes its block from candidate selection, so coldest-first queries naturally advance; a failed conversion stops the batch because the owner-aware interface has no cursor past a still-compressed failure, and immediate retry would select the same block.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.7's swap invariant spans object ownership, clone-sharing reference cardinality, encryption and compressed-pool retirement. Batching only the cryptographic publication would make every caller reimplement the most safety-critical half; batching tarwin-mm's atomic owner conversion keeps the serialized copy/lifetime ordering in one place while preserving the fixed 32-block bound. Tests: `ObjectSwapBatchTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3062, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
