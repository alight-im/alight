import DocKit

/// DocKit conversion of `SY-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-039 — KernelEdgeWaitQueue has interrupt-safe forms of admission, timed admission, FIFO and…", path: "tarwin/decisions/sy/sy-039-kerneledgewaitqueue-has-interrupt-safe-forms-of-admission-f6bc689d")
enum DecisionSY039KerneledgewaitqueueHasInterruptSafeFormsOfF6BC689D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelEdgeWaitQueue` has interrupt-safe forms of admission, timed admission, FIFO and selective wake, owner consumption, timeout/cancellation and wake-evidence reads. Each masks before taking the queue gate and restores the exact caller token immediately after releasing it. `ThreadParker` composes the same forms for parking, timed parking, unpark publication, owner wake consumption and timeout/cancellation; the atomic token fast path and compare-exchange remain outside the mask because they do not take the queue gate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Gate-protected edge waiting is the primitive beneath scheduler sleeping and blocking composition, so it is exactly the state an interrupt-driven wake, timeout or cancellation can share with a lower-priority waiter on one CPU. Masking only around gate ownership preserves the queue's FIFO admission, publication snapshot, exactly-once wake/token and timeout ordering while removing the same-CPU spin deadlock shape of SY-037 and SY-038. Moving condition, clock or ready edges outside the mask would change the atomic edge; leaving callbacks or token publication unmasked would not itself stop an interrupt from spinning on the already held gate. Tests: interrupt ordering cases in `EdgeWaitQueueTests` and `ThreadParkerTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 231, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
