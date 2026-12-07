import DocKit

/// DocKit conversion of `UP-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-069 — FileTrainDownloadBacking(tessera:node:stagingBytes:) prepares the service's download…", path: "tarwin/decisions/up/up-069-filetraindownloadbacking-tessera-node-stagingbytes-695999d6")
enum DecisionUP069FiletraindownloadbackingTesseraNodeStagingbytes695999D6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `FileTrainDownloadBacking(tessera:node:stagingBytes:)` prepares the service's download file itself: open the node read/write, take an exclusive byte-range lock over the required journal-plus-staging prefix before inspecting size, grow a short file to exactly that size and flush the growth with `.all`, then recheck it before use. A file already large enough is never truncated or rewritten, because its excess bytes may be the download being resumed. The lock is held until `close` and released explicitly before the file handle is closed; every preparation failure closes the handles it owns and unlocks a lock already taken. Namespace creation and placement are still service policy, and the initializer that takes an already open File remains the low-level adapter. Measured: preparation adds a constant sequence of six file operations before any download traffic; `file train download backing write, read and flush` remains the steady-state cost in `tarwin-update-bench`. Tests: `FileDownloadBackingTests.preparingANodeLocksItBeforeGrowingItAndNeverTruncatesIt` and `FileDownloadBackingTests.aFailedPreparationReleasesTheLockAndEveryHandle`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        UP-062 made exact file I/O available but deliberately left opening and sizing to an unspecified service composition. That left two reliability gaps in §29.1's resumable download: a second service process could write the same alternating journal records and staged bytes concurrently, and a new empty file was not necessarily large enough before the first positional write. Locking before resize is the root fix for the race between two preparers, while never shrinking preserves bytes a restart may still need; requiring an existing namespace node keeps directory and volume policy outside the storage adapter.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 136, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
