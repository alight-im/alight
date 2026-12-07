import DocKit

/// DocKit conversion of `DV-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-049 — Virtio-blk restart replay keeps a monotonic driver-local publication sequence for every…", path: "tarwin/decisions/dv/dv-049-virtio-blk-restart-replay-keeps-a-monotonic-driver-5101289d")
enum DecisionDV049VirtioBlkRestartReplayKeepsA5101289D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Virtio-blk restart replay keeps a monotonic driver-local publication sequence for every live split-ring submission. Descriptor indices and available-ring positions are not ordering evidence after out-of-order completion or descriptor reuse. Device reset first retires the old ring into exact cookie order; requests whose terminal completion was already accepted are absent, and the replacement queue republishes the surviving requests in that exact order. Replay is resumable at a cookie frontier: a cookie advances only after replacement-ring publication succeeds, so an uncertain attempt is retried without duplication or reordering. New submissions are refused while that frontier is nonempty, so younger work cannot pass preserved older writes on the replacement ring. If the old queue metadata cannot prove exact order, restart fails closed rather than guessing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.6 requires outstanding block requests to be preserved and replayed without exposing driver failure, but does not define how a virtio driver reconstructs request order after reset. Virtio completions may be out of order and descriptor slots are reused, so neither descriptor index nor ring position is sufficient evidence. A private monotonic sequence is the narrowest exact ordering record; failing closed when it is inconsistent is required because reordering writes can violate block-layer conflict ordering.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1157, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
