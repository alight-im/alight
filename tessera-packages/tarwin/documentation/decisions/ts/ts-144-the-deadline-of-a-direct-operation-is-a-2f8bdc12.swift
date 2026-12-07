import DocKit

/// DocKit conversion of `TS-144` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-144 — The deadline of a direct operation is a one-shot timer on the processor the thread…", path: "tarwin/decisions/ts/ts-144-the-deadline-of-a-direct-operation-is-a-2f8bdc12")
enum DecisionTS144TheDeadlineOfADirectOperation2F8BDC12 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The deadline of a direct operation is a one-shot timer on the processor the thread left, with the tolerance of the caller's class unless one is given. When it fires, `interruptThreadWork` releases the scheduler lock and calls `KernelSchedulerPlatform.directWaitExpired` on that processor; the owner of the wait ends it with `withdraw(_:now:end:)` or `revoke(_:now:end:)`, and the thread's `direct` returns that `KernelDirectEnd` (`resumed`, `deadline`, `cancelled`). A deadline already past at entry is reported the same way once the body has run. A hook that ends nothing leaves the thread waiting without a deadline.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.4 gives Service.receive and Channel.call a deadline, and only the owner of the wait can take the thread out of its service's queue, under its own lock. A receiver token is bound to the run queue it parked on, so the timer and the report stay on that processor.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2481, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
