import DocKit

/// DocKit conversion of `UP-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-066 — A download store also restores staged bytes: TrainDownloadStore.loadStaged copies an…", path: "tarwin/decisions/up/up-066-a-download-store-also-restores-staged-bytes-d805d56b")
enum DecisionUP066ADownloadStoreAlsoRestoresStagedD805D56B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A download store also restores staged bytes: `TrainDownloadStore.loadStaged` copies an exact range of the durable staging bytes back into the caller's staging memory, while a store whose memory is itself durable may answer without copying. `storedTrainDownload` restores in two phases: first the fixed manifest-and-signature-capacity prefix that the checkpoint's manifest authentication reads, then, once the authenticated manifest sizes the artifacts, the contiguous prefix through the byte count the checkpoint records (`TrainDownload.persistedPrefixBytes`). Bytes after that prefix are not part of the stored progress and are never read, so restart does not fault in or scan the whole staging file. A restore failure starts a new download rather than resuming from bytes the store did not produce. `JournaledTrainDownloadStore` implements the restore as one exact backing read at `trainDownloadStagingOffset + range.lowerBound`. Measured: `download staging restore` at 8 and 256 MiB in `tarwin-update-bench`. Tests: `UpdateRoundTests.aRestartRestoresOnlyThePrefixTheRecordCovers`, with the existing power-cut round tests now restarting into fresh nonzero-filled memory.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        UP-054 made staged bytes durable before the checkpoint that names them, but left their return to fresh staging memory implicit in the phrase "a file of the data volume, mapped". That made correct resumption depend on one possible composition rather than the store contract, and a non-mapped file backing had no way to continue without losing already acknowledged progress. The two-phase restore is needed because the artifact sizes are untrusted until the signed manifest has been read and authenticated; after that point the checkpoint itself bounds exactly how much of the current artifact must be restored.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2150, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
