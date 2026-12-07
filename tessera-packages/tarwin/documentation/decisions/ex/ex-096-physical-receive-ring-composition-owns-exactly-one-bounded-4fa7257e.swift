import DocKit

/// DocKit conversion of `EX-096` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-096 — Physical receive-ring composition owns exactly one bounded RX queue for each dense hardware queue number.", path: "tarwin/decisions/ex/ex-096-physical-receive-ring-composition-owns-exactly-one-bounded-4fa7257e")
enum DecisionEX096PhysicalReceiveRingCompositionOwnsExactly4FA7257E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Physical receive-ring composition owns exactly one bounded RX queue for each dense hardware queue number. Completions are meaningful only for their named queue, so the bridge routes the whole record before validating id, epoch and capacity there; numeric frame ids are queue-local and may repeat across queues. One writable pin may be live on only one hardware queue at a time, and delivery returns its original IOVA with its byte count so refill does not depend on foreign memory state. Stopping and draining the memory domain is one atomic recovery decision: either every queue is stopped and every resident pin is reclaimed in dense queue order, or no queue is mutated.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 21.4 requires one ring pair per hardware queue, and queue ownership is part of pin lifetime. A global frame-id namespace would invent a cross-queue contract the ring format does not define, while duplicate cross-queue pin ownership would make DMA write ownership ambiguous. Atomic recovery prevents the composed interface from reaching a state in which one hardware queue has returned DMA-owned pins while another still considers the same memory domain active.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 788, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
