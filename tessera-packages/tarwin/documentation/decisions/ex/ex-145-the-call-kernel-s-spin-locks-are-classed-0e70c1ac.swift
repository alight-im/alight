import DocKit

/// DocKit conversion of `EX-145` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-145 — The call kernel's spin locks are classed for lock-order validation (LockClasses.swift…", path: "tarwin/decisions/ex/ex-145-the-call-kernel-s-spin-locks-are-classed-0e70c1ac")
enum DecisionEX145TheCallKernelSSpinLocks0E70C1AC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The call kernel's spin locks are classed for lock-order validation (`LockClasses.swift`, classes 16 to 22: process state, job tree, event slot, task pool gate, thread pool gate, event pool gate, wait pins). `CallKernelLockOrderTests` runs calls of every provider from several threads under an installed validator and requires that no cycle is reported, nothing stays held and no pair of classes was taken in both orders.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15.1. The order of EX-134 and EX-136 was a comment; the debug build now records what the calls actually do and stops on a contradiction. The recorded order refines EX-136 in one place: an event slot's lock is taken before the job-tree lock, never after, because publishing an event installs its handles under the slot lock and a tightened job handle limit is applied there under the tree lock (`ProcessCallState.writing`); the tree lock is held over wait-table buckets and the wait pins only.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 935, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
