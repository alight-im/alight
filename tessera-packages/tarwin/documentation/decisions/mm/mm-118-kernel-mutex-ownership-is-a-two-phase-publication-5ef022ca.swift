import DocKit

/// DocKit conversion of `MM-118` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-118 — Kernel mutex ownership is a two-phase publication.", path: "tarwin/decisions/mm/mm-118-kernel-mutex-ownership-is-a-two-phase-publication-5ef022ca")
enum DecisionMM118KernelMutexOwnershipIsATwo5EF022CA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel mutex ownership is a two-phase publication. Fast acquisition first publishes the owner word with an internal publishing bit, writes base and inherited scheduling state, then clears the bit; handoff uses the same protocol, while unlock without waiters zeroes owner state before publishing the free word. Slow-path queueing and scheduler inheritance snapshots wait only for that bounded non-sleeping transition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The old order published ownership before the scheduling state was complete and, when unlocking without waiters, published the free word before zeroing the old state. A fast acquirer could initialize new ownership and then have its context and precedence overwritten by the prior owner's zeroing stores, corrupting later inheritance restoration; the contention regression test fails against that ordering. The publishing bit is internal synchronization state, not a new syscall or scheduler layout.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 846, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
