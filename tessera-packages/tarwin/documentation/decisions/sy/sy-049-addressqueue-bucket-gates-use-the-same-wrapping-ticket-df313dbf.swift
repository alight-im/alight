import DocKit

/// DocKit conversion of `SY-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-049 — AddressQueue bucket gates use the same wrapping-ticket FIFO mechanism as…", path: "tarwin/decisions/sy/sy-049-addressqueue-bucket-gates-use-the-same-wrapping-ticket-df313dbf")
enum DecisionSY049AddressqueueBucketGatesUseTheSameDF313DBF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `AddressQueue` bucket gates use the same wrapping-ticket FIFO mechanism as `KernelSpinLock`, shared as the package-internal `TicketSpin`: arrival claims the next ticket once, waiting reads only the owner ticket, release advances it once and the requeue nesting/lock-order discipline is unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        SY-043 removed starvation from the named spinlock primitive, but the §15.2 wait table still carried a private test-and-set gate. A continuous stream of wake, timeout, cancellation or requeue operations could therefore starve an earlier waiter indefinitely on a many-CPU machine even though every higher-level queue inside the critical section was FIFO. Sharing one ticket mechanism removes the divergent implementation instead of adding a second fairness contract; bucket critical sections remain short, allocation-free and exact. Test: `SpinLockTests.testAddressBucketWaitingAcquisitionIsFIFO`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 56, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
