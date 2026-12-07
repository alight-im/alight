import DocKit

/// DocKit conversion of `KC-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-016 — kcore KernelRwLock uses one fixed 64-bit state word: active shared owners in bits…", path: "tarwin/decisions/kc/kc-016-kcore-kernelrwlock-uses-one-fixed-64-bit-state-6e8f273e")
enum DecisionKC016KcoreKernelrwlockUsesOneFixed646E8F273E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        kcore `KernelRwLock` uses one fixed 64-bit state word: active shared owners in bits 0...31, the exact joined waiting-writer count in bits 32...62, and the exclusive-active bit in bit 63. The first waiting writer closes the lock to new shared owners; acquisition is uninterruptible, so a joined writer leaves the count only by becoming owner. Readers and writers sleep on separate generation words, with state transition, generation publication and wake ordered in that sequence to close queueing races. Shared and exclusive ownership registration is scheduler metadata behind `KernelRwLockBackend`: the backend tracks all owners per lock address for priority inheritance and applies late registration retroactively to already queued waiters. Writer wakeups are one at a time but not FIFO tickets; section 15.1 requires writer preference, not writer FIFO ordering.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15.1 requires a sleeping RwLock with writer preference and priority inheritance, but does not define how multiple shared owners participate in inheritance. Encoding one owner in the wait word works only for Mutex, while fixed per-lock reader tables would either impose an artificial reader limit or allocate implicitly. Scheduler registration is therefore the narrow boundary: kcore owns the exact fixed state machine and generation lost-wakeup protocol, while the scheduler, which already owns thread identity and donation, owns the variable ownership associations. The separated generation words avoid waking readers for writer-only progress and vice versa; exact writer-set membership is semantic because writer preference depends on it, while the shared waiter count remains only an ordered wake-avoidance hint.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1533, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
