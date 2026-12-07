import DocKit

/// DocKit conversion of `SY-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-043 — KernelSpinLock acquisition is a wrapping-ticket FIFO.", path: "tarwin/decisions/sy/sy-043-kernelspinlock-acquisition-is-a-wrapping-ticket-fifo-5b90f472")
enum DecisionSY043KernelspinlockAcquisitionIsAWrappingTicket5B90F472 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelSpinLock` acquisition is a wrapping-ticket FIFO. Arrival claims the next ticket by one atomic compare-exchange, waits only by reading the owner ticket, and release advances the owner ticket once. `tryLock` succeeds only by compare-exchanging the next ticket from the current owner value, so failure never consumes a ticket and success cannot overtake a queued waiter.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15.1 does not require spinlock ordering, but an unordered test-and-set admission lets a continuous stream of later arrivals starve an earlier waiter indefinitely on a many-CPU machine, which violates Tarwin's scale rule for the primitive beneath every other lock. A ticket keeps waiting lines shared exactly as the old read-only spin did while making handoff order exact without allocation or caller storage. The owner word has only the owning context as its writer, so release needs no read-modify-write. Tests: `SpinLockTests.testWaitingAcquisitionIsFIFO` beside the existing mutual-exclusion, try-lock and contention benchmarks.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 197, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
