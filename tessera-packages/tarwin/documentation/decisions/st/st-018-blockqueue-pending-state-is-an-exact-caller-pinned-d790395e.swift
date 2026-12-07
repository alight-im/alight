import DocKit

/// DocKit conversion of `ST-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-018 — BlockQueue pending state is an exact caller-pinned BlockSlot slab shared with the completion-port binding.", path: "tarwin/decisions/st/st-018-blockqueue-pending-state-is-an-exact-caller-pinned-d790395e")
enum DecisionST018BlockqueuePendingStateIsAnExactD790395E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `BlockQueue` pending state is an exact caller-pinned `BlockSlot` slab shared with the completion-port binding. A slot holds scheduler command/state/replay fields plus the reservation and terminal status for that same operation; never-reused request IDs supply ordering, so slot reuse does not reorder conflicts. Unbound direct completions clear the ID immediately, while port-backed completions keep it until DMA retirement and reservation release reset the whole slot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.2 forbids implicit kernel allocation and §20.2 makes block ordering kernel state, but the spec does not say where pending scheduler storage lives. A growable Swift array both allocated implicitly and separated scheduler lifetime from the already fixed completion slab. Unifying one operation per fixed slot removes those paired lifecycle invariants and keeps every scan bounded by registered capacity rather than completion history. Request-ID ordering is necessary because physical slot order is reuse order, not submission order.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1376, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
