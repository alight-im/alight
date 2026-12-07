import DocKit

/// DocKit conversion of `MM-244` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-244 — A fault that will publish the backing it classified (none, pagerRead, pagerWriteUpgrade…", path: "tarwin/decisions/mm/mm-244-a-fault-that-will-publish-the-backing-it-1c978685")
enum DecisionMM244AFaultThatWillPublishThe1C978685 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A fault that will publish the backing it classified (`none`, `pagerRead`, `pagerWriteUpgrade` operations) takes its handoff-ledger admission in `VirtFaultDirector.begin`, before backing I/O may leave the memory owner's serialization, and publication validates that admission's generation. An admission is an epoch proof, never a consumer: it does not block or delay any backing transfer, it converts into exactly one consumer in the same serialized step as publication, and it is withdrawn on every failure, retry or cancellation path. When a storage handoff closes the backing epoch while such a fault is in flight, the record's release strands the admission handle's generation, so publication is refused and the access retries as a fresh fault rather than mapping storage the object no longer owns. Withdrawal of the last admission of an empty, unmutated open epoch closes the record; frame reuse is never poisoned because a reused backing key simply opens a new epoch. Replacement-producing operations (zero fill, copies, decompression, swap-in) admit only when their replacement identity is known, since storage created by the completion itself cannot have been targeted by a transfer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.5 resolves file and anonymous pages through backing I/O that leaves the memory owner's serialization, but does not state how publication proves the backing it classified is still the object's storage when the I/O completes. Without a begin-time epoch proof, compression, swap or eviction could complete a handoff of the exact frame during the fault's I/O and the fault would publish a translation of storage already handed off or reused. Generation-validated admission is the exact mechanism because a stale handle can never match again, while consumer counts cannot express a translation that does not exist yet. Tests: `VirtFaultDirectorTests.testInFlightFaultLosingBackingEpochNeverPublishesHandedOffStorage`, `testPublicationDuringUnrelatedTransferIsRefusedAndRetried`, `testConcurrentFaultsShareOneEpochWithoutClosingEachOther` and `testCancellationWithdrawsBeginAdmissionWithoutStrandingTheEpoch`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3028, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
