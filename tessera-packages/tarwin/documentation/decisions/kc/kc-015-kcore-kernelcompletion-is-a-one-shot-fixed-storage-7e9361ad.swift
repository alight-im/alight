import DocKit

/// DocKit conversion of `KC-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-015 — kcore KernelCompletion is a one-shot fixed-storage 64-bit wait-on-address word with no…", path: "tarwin/decisions/kc/kc-015-kcore-kernelcompletion-is-a-one-shot-fixed-storage-7e9361ad")
enum DecisionKC015KcoreKernelcompletionIsAOneShot7E9361AD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        kcore `KernelCompletion` is a one-shot fixed-storage 64-bit wait-on-address word with no reset operation, while `KernelWaitQueue` is a fixed-storage 64-bit condition-generation word. `wakeOne` and `wakeAll` advance the generation even when no sleeper exists; a waiter samples the generation in the same serialization as its false condition check and the scheduler queues it only while that exact word remains unchanged. A separate seq-cst waiter count is only a wake-avoidance hint: waiters increment before loading the watched word and decrement after leaving the backend, while signalers publish the watched-word transition before loading the count, so either the waiter observes the transition or the signaler observes the waiter. Wake outcomes distinguish scheduler interruption from a signal, but a signal is only an instruction to re-evaluate the caller-owned condition. The wait backend now exposes width-exact `wait32`, ownerless `wait64` and one width-independent `wake`; only the 32-bit owner-word form carries a priority-inheritance owner token.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15.1 requires WaitQueue and Completion but does not define their lost-wakeup or re-use semantics. A one-shot completion avoids ABA across threads already committed to a scheduler queue; separate fixed objects represent separate epochs. Generation sampling makes signals that race the transition from condition checking to queueing visible without allocating waiter nodes or placing a mutable waiter count in the exact word the backend compares. Wake count alone cannot encode condition state, so advancing the generation even with no current sleeper is the correctness-preserving design; the separate ordered count then removes avoidable wake-table work without weakening that proof, and a transient overestimate costs only an extra wake. Returning re-evaluation evidence rather than condition truth keeps kcore from inventing each subsystem's predicate. Width-exact waits mirror section 15.2 while keeping PI limited to the owner-word shape that names one owner.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1525, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
