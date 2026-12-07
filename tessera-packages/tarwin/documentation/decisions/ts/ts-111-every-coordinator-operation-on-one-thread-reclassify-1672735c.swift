import DocKit

/// DocKit conversion of `TS-111` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-111 — Every coordinator operation on one thread (reclassify, reclassifyDeadline…", path: "tarwin/decisions/ts/ts-111-every-coordinator-operation-on-one-thread-reclassify-1672735c")
enum DecisionTS111EveryCoordinatorOperationOnOneThread1672735C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every coordinator operation on one thread (`reclassify`, `reclassifyDeadline`, `removeThread`, and each member in `applyWorkIntervalBoosts`) takes the thread's CPU from the caller, as wake does (TS-109): the thread's owner records the CPU at creation and at every migration the coordinator reports. The coordinator checks that the named queue holds the thread and answers `unknownThread` otherwise; it never searches the queues, so the cost does not grow with the CPU count (`SMPResidentTests.testThreadMutationCostIsIndependentOfCPUCount`). A thread resident on two queues can no longer be observed here, so the `ambiguousThread` rejection is gone; the queues themselves refuse to import a thread they already hold.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        12.4, 12.5, 12.8
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1621, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
