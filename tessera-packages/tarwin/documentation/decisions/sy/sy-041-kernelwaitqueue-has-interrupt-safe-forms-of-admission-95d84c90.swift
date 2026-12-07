import DocKit

/// DocKit conversion of `SY-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-041 — KernelWaitQueue has interrupt-safe forms of admission, excluded admission…", path: "tarwin/decisions/sy/sy-041-kernelwaitqueue-has-interrupt-safe-forms-of-admission-95d84c90")
enum DecisionSY041KernelwaitqueueHasInterruptSafeFormsOf95D84C90 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelWaitQueue` has interrupt-safe forms of admission, excluded admission, cancellation, FIFO wake and queued-cardinality reads, and `KernelCompletion` composes them for wait admission, completion and cancellation. Each form masks before taking the queue gate and restores the exact caller token only after the gate is released; the exclusion predicate, the FIFO drain and every ready publication keep their positions inside the gate, now inside the masked section.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Wait queues and completions are exactly the state an interrupt-driven producer shares with a lower-priority waiter on one CPU: a device interrupt completing a completion or waking a condition while its interrupted victim holds the queue gate is the same-CPU spin deadlock shape of SY-037 to SY-040. Keeping the predicate and publications inside the mask preserves the atomic edge the unmasked forms establish; masking only around the outer call would be easy to miss at every call site. `isComplete` needs no mask because it reads one atomic word and never takes the gate. Tests: `WaitQueueInterruptTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 216, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
