import DocKit

/// DocKit conversion of `DV-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-067 — Virtio-input used-ring entries are untrusted even when the driver currently has no live…", path: "tarwin/decisions/dv/dv-067-virtio-input-used-ring-entries-are-untrusted-even-3cc860a7")
enum DecisionDV067VirtioInputUsedRingEntriesAre3CC860A7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Virtio-input used-ring entries are untrusted even when the driver currently has no live buffer: polling consumes the ring whenever the queue is live, so an out-of-range or unowned descriptor head poisons the queue at its interrupt-time position rather than lying latent until a later submission. A descriptor head is ring ownership rather than permanent pin identity. Once that head has been reused for a newer submission, the same used entry is indistinguishable from the newer buffer's valid completion; only an unused or unowned head is malformed evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The virtio split-ring used element names a descriptor head, while the input driver's cookies and DMA pins are private driver state. Refusing to consume entries merely because no pin is live would let a malicious device place malformed evidence where it collides with later work and would contradict the driver's fail-closed completion rules. Conversely, treating a reused head as a duplicate of its old pin would falsely break honest operation because descriptor ownership legitimately moves to the next submission after a valid used completion.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1175, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
