import DocKit

/// DocKit conversion of `UP-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-054 — A download's backing is a JournaledTrainDownloadStore over byte storage…", path: "tarwin/decisions/up/up-054-a-download-s-backing-is-a-journaledtraindownloadstore-over-b42fd7d2")
enum DecisionUP054ADownloadSBackingIsAB42FD7D2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A download's backing is a `JournaledTrainDownloadStore` over byte storage (`TrainDownloadBacking`: exact reads and writes plus a flush that answers when writes are durable). The record journal occupies the first two slots of the backing, 4096 bytes apart, and the staging bytes follow it at `trainDownloadStagingOffset`; staged bytes are copied there and flushed before the checkpoint record is written. Keeping the journal first gives it one location however large the staging memory is, so a restarted service finds it before it has reasoned about the train's sizes. A slot's entry is 280 bytes: `TDRJ` revision 1, a kind (record or discarded), a little-endian generation, the record length, reserved zeros, the 224-byte checkpoint itself for a record, and SHA-256 of the fixed bytes before the digest. Every replacement or discard writes the next generation into the slot chosen by that generation and flushes it; loading reads both slots and uses the newest generation whose kind, lengths, reserved bytes and digest are whole. A damaged slot is simply absent; when the newest whole generation is a tombstone there is no record, and when a tombstone itself is torn an older record may reappear, which is safe because repeating the installation is idempotent. A slot that cannot be read at all is different: loading may use the other slot, but no replacement is written until both slots answer, because a fault that hides the newest generation must not let the sequence restart at an older one and overwrite it when the fault clears. `trainDownloadBackingBytes(stagedBytes:)` is the backing's required size. The record format is independent of the 224-byte checkpoint format, which is unchanged. Measured: `download record journal replacement` and `download record journal continuation`, and the update-round benchmark now uses this store. Tests: `DownloadStoreTests`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        UP-051's record digest discovers a torn record but cannot repair it: treating it as no record could throw away a whole verified download, while §29.1's service may be restarted by a crash, a live activation or a power cut at any point. Two generationed copies make the previously acknowledged record available when the newest write is torn, so one torn write does not lose acknowledged progress; block separation keeps that torn block from damaging both copies. A tombstone must be generationed too, or an older record would win over a completed discard. The byte-storage interface is the same integration boundary as the rest of the package: the update service binds it to its data-volume file, while the journal format, ordering and validation are implemented once without allocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2140, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
