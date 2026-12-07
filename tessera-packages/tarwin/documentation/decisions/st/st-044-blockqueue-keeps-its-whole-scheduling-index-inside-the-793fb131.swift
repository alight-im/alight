import DocKit

/// DocKit conversion of `ST-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-044 — BlockQueue keeps its whole scheduling index inside the caller-pinned BlockSlot slab…", path: "tarwin/decisions/st/st-044-blockqueue-keeps-its-whole-scheduling-index-inside-the-793fb131")
enum DecisionST044BlockqueueKeepsItsWholeSchedulingIndex793FB131 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `BlockQueue` keeps its whole scheduling index inside the caller-pinned `BlockSlot` slab: empty-slot list, request-ID buckets, acceptance-order list, two range treaps (reads; block-changing operations) augmented with the furthest end LBA, per-operation counts of earlier conflicting operations and of later waiting ones, ready treaps per hardware queue and ready level, the flush list and the replay list. Treap heap order is a fixed mix of the request ID. Per-queue counters and ready roots are stored in the slot whose index is the queue number, so registration requires `queueCount <= pendingLimit` and at most 2^31 - 1 slots.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 20 does not say how the scheduler finds the next request. Rescanning the slab made every dispatch quadratic in the pending limit, which a device with tens of thousands of pending requests cannot afford. Keeping the index in the slab preserves the no-allocation rule and the existing registration interface; ID-derived heap order keeps tree depth independent of the LBAs clients choose. A slab smaller than the queue count could never use every queue.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1651, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
