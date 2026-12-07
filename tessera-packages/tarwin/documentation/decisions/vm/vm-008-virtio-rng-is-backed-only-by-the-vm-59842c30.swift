import DocKit

/// DocKit conversion of `VM-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-008 — virtio-rng is backed only by the VM-scoped host entropy service: bytes are never…", path: "tarwin/decisions/vm/vm-008-virtio-rng-is-backed-only-by-the-vm-59842c30")
enum DecisionVM008VirtioRngIsBackedOnlyBy59842C30 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        virtio-rng is backed only by the VM-scoped host entropy service: bytes are never synthesized, reused or padded. A posted device-writable chain is preflighted before entropy is requested, service output is bounded by the configured quota and writable capacity, and an empty service leaves the head unconsumed. Consumption is retried from the host-readiness continuation rather than requiring a second guest kick; a zero-length descriptor is consumed without consuming entropy.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.3 requires virtio-rng but does not specify host-entropy starvation behavior. Fabricating or repeating bytes would violate the device's security purpose, while dropping the posted buffer would make guest progress depend on a race. Backpressure plus continuation is the only definite behavior that neither corrupts the ring nor weakens entropy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1206, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
