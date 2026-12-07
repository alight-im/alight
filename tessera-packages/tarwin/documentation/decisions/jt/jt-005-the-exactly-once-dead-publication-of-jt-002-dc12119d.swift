import DocKit

/// DocKit conversion of `JT-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "JT-005 — The exactly-once Dead publication of JT-002 is consumed only when a real observer receives it.", path: "tarwin/decisions/jt/jt-005-the-exactly-once-dead-publication-of-jt-002-dc12119d")
enum DecisionJT005TheExactlyOnceDeadPublicationOfDC12119D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The exactly-once Dead publication of JT-002 is consumed only when a real observer receives it. The observerless compatibility forms of `kill` and `detach` mark jobs terminal and account population exactly as before, but neither publish nor mark a Dead transition made; a later observer-carrying kill or detach of the same tree state still reports the transition exactly once. `ProcessExecution` construction performs every failable step before job attachment, so no rollback detach ever follows attach: the tree never observes the population of a process that does not exist, and no observerless path can be the final decrement of a condemned job.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §11.5 requires a job with no process left that can have none again to signal TERMINATED. An observerless kill of an already-empty job, or a rollback detach after a concurrent ancestor kill, otherwise ate the exactly-once publication with no observer present, and the composition's later observer-carrying kill found the transition already consumed — a waiter on the job object slept forever. Exactly-once delivery is meaningful only to a receiver; treating observerless forms as non-consuming preserves the single publication edge for the composition that actually delivers the object signal. Tests: `JobTreeTests.testObserverlessKillOfEmptyJobKeepsDeadTransitionPublishable`, `testObserverlessDetachOfKilledJobKeepsDeadTransitionPublishable`, `testObserverCarryingKillPublishesEmptyJobExactlyOnce`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3116, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
