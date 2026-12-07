import DocKit

/// DocKit conversion of `SY-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-040 — AddressQueue has interrupt-safe forms of address, sleep and object admission…", path: "tarwin/decisions/sy/sy-040-addressqueue-has-interrupt-safe-forms-of-address-sleep-af5f30ee")
enum DecisionSY040AddressqueueHasInterruptSafeFormsOfAF5F30EE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `AddressQueue` has interrupt-safe forms of address, sleep and object admission, timeout/cancellation completion, physical and object wake publication, and requeue. Each form masks before taking bucket gates and restores the exact caller token only after every acquired gate is released. Requeue uses one mask across the ordered source/target pair; admission keeps its pinned-word or object-level samples, clock sample, insertion or private retraction and scheduler block publication inside the same masked section.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15.2's wait table is shared by scheduler sleeping, synchronous object waiting, timeout timers, cancellation and interrupt-driven publication. The old contract required every caller to prevent same-CPU interrupt re-entry around paths whose internal bucket critical sections it did not control; missing that discipline deadlocks an interrupted gate holder, while masking only the spin itself would move the word/clock/ready edges outside the atomic publication edge. The unmasked forms remain for callers with outer interrupt exclusion and preserve their exact semantics; the interrupt forms close the same-CPU window without changing FIFO order, object snapshots, width validation or exactly-once completion. Tests: `AddressQueueInterruptTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 223, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
