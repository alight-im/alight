import DocKit

/// DocKit conversion of `RC-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-024 — Resident compression execution is one bounded batch (executeCompressionBatch) of at…", path: "tarwin/decisions/rc/rc-024-resident-compression-execution-is-one-bounded-batch-7ce92d7e")
enum DecisionRC024ResidentCompressionExecutionIsOneBounded7CE92D7E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Resident compression execution is one bounded batch (`executeCompressionBatch`) of at most 32 coldest-first candidates from tarwin-mm's indexed candidate class. Translations are revoked before the resident frame is copied and released; a revocation or mechanism refusal stops the batch rather than reselecting the same still-resident candidate forever. Memory tags travel exactly: the untagged logical frame is attempted first and succeeds precisely for all-zero tags, and otherwise the same page is compressed as a tagged frame, so a nonzero MTE tag set is compressed alongside its page while the common frame pays nothing. Pool accounting is republished to the directory as absolute totals after the batch, so a missed or retried batch cannot drift the directory.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 13.6 and 13.11 require compression of cold anonymous pages with their tags but do not state how the pressure thread turns a ladder assignment into bounded work. Revocation-first ordering is the only safe sequence — copying a page whose translations were never revoked races its writer — and stop-at-failure is forced by the candidate interface having no skip cursor: reselecting a failed candidate would spin the bounded pass on one page. Absolute accounting republishing is the integrity rule that keeps the directory exact without depending on per-mutation delta fidelity. Tests: `compressionBatchCompressesColdResidentPagesAndPublishesAccounting`, `compressionBatchStopsAtFailedCandidate`; benchmark: `ReclaimScaleBenchmarkTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3064, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
