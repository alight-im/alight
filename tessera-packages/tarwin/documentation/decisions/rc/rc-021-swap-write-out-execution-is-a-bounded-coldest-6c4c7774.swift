import DocKit

/// DocKit conversion of `RC-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-021 — Swap write-out execution is a bounded coldest-first batch (executeSwapBatch) of at most 32 candidate blocks.", path: "tarwin/decisions/rc/rc-021-swap-write-out-execution-is-a-bounded-coldest-6c4c7774")
enum DecisionRC021SwapWriteOutExecutionIsA6C4C7774 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Swap write-out execution is a bounded coldest-first batch (`executeSwapBatch`) of at most 32 candidate blocks. Publication never removes the compressed source, so every selected candidate — published, skipped or refused — becomes the scan cursor; a pass-global ledger/backing write failure stops the batch, while missing owner metadata skips only that block. Reports carry fixed inline source/publication pairs, the compressed reference cardinality every migration must honor, and ciphertext totals for owner retargeting and accounting.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.7 writes the compressed pool's coldest segments to swap but does not define a batch walk. Because a compressed copy must survive until owners are retargeted, success cannot use the remove-and-continue cursor rule of recompression; using the still-live candidate as cursor is the only rule that neither republishes it nor scans pool history. The fixed report preserves exact transactional evidence without allocating under the memory lock. Tests: `SwapBatchExecutionTests`; scale evidence in `ReclaimScaleBenchmarkTests.testSwapBatchCostDoesNotGrowWithUnrelatedCompressedMemory`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3061, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
