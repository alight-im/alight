import DocKit

/// DocKit conversion of `TS-155` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-155 — OneShotTimers.maximumSlots publishes the fixed 65,536-entry width one timer queue…", path: "tarwin/decisions/ts/ts-155-oneshottimers-maximumslots-publishes-the-fixed-65-536-da79ae9a")
enum DecisionTS155OneshottimersMaximumslotsPublishesTheFixed65DA79AE9A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `OneShotTimers.maximumSlots` publishes the fixed 65,536-entry width one timer queue accepts, and `KernelScheduler.storageBytes` admits no wider per-CPU timer queue. `timerSlots` is therefore exactly the capacity `compose` can construct. Section 32's per-process timer-object quota remains the object owner's aggregate accounting across the queues it creates; the scheduler's use of the width for sleeping threads is a composition capacity ceiling, not enforcement of that row.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.2 requires bounded timer queues but does not bound simultaneous thread-deadline sleeps on one CPU. `OneShotTimers` already refused wider backing while the scheduler sized storage for up to 2^20 slots, so `storageBytes` could describe a composition `compose` necessarily rejected. Sharing the one implemented bound removes that inconsistency without changing any composition that could previously be built; the width matches section 32's timer scale, while fixed caller-pinned storage keeps arming, cancellation and expiry bounded and logarithmic. `KernelSchedulerTests` composes the widest admitted queue and refuses one entry past it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2492, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
