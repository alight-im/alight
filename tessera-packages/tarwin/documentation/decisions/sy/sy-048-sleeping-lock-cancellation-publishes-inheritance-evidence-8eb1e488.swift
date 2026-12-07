import DocKit

/// DocKit conversion of `SY-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-048 — Sleeping-lock cancellation publishes inheritance evidence inside the same state gate as the waiter removal.", path: "tarwin/decisions/sy/sy-048-sleeping-lock-cancellation-publishes-inheritance-evidence-8eb1e488")
enum DecisionSY048SleepingLockCancellationPublishesInheritanceEvidence8EB1E488 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sleeping-lock cancellation publishes inheritance evidence inside the same state gate as the waiter removal. `KernelMutex.cancel` reports the sole owner's exact post-cancellation base and inherited state through `MutexOwnerState`; `KernelRwLock.cancel` activates readers admitted by cancelling a writer, publishes every active owner's exact final `RwOwnerState`, and only then emits their wake evidence. Reader-writer handoff wake evidence (`RwWake`) now carries the newly activated owner's inherited context and precedence, matching mutex handoff evidence. Interrupt-safe cancellation forms preserve the same publication positions inside their masked sections.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15.1 requires priority inheritance through sleeping locks, but cancellation previously recomputed the maximum donation internally and left the scheduler to snapshot owners after the gate had been released. Another admission, handoff or cancellation could make that snapshot describe a different queue state, while a cancellation-induced reader grant had no inheritance evidence at all. Batched reader activation no longer lets one member of the same atomic batch donate to another: readers left queued because owner-slot capacity is full still donate, while readers activated in the same batch do not. Publishing inside the existing gate adds no scan: mutex cancellation remains heap-bounded, and reader-writer cancellation folds publication into the active-owner pass needed to install that exact final inheritance. Tests: `KernelLockTests` exact publication/order cases; benchmarks: cancellation publication at scale in `MutexPerformanceTests` and `RwLockPerformanceTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 73, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
