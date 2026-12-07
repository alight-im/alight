import DocKit

/// DocKit conversion of `TS-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-018 — Run-queue migration transfers only quiesced suspended, ready or sleeping threads…", path: "tarwin/decisions/ts/ts-018-run-queue-migration-transfers-only-quiesced-suspended-a75d31c5")
enum DecisionTS018RunQueueMigrationTransfersOnlyQuiescedA75D31C5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Run-queue migration transfers only quiesced suspended, ready or sleeping threads through a state-exact snapshot. The destination preflights capacity and realtime admission before source removal; export revalidates the exact snapshot and leaves the source unchanged on mismatch. EEVDF lag is rebased onto the destination class clock, starvation age and partial slice service survive, deadline releases are caught up on the shared monotonic clock, and a ready import dispatches through SchedulerHeart. Running, receiving and serving threads fail closed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.8 requires migration and cluster-first pull balancing but does not define the transfer representation. Snapshot validation prevents a stale queue mutation from moving the wrong state; lag rebasing follows TS-017, while donated synchronous-IPC execution and live machine frames are CPU-local and cannot be represented by a run-queue value.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 660, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
