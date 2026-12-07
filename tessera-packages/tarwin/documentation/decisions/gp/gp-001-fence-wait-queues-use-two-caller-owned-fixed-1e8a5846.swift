import DocKit

/// DocKit conversion of `GP-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-001 — Fence wait queues use two caller-owned fixed heaps sharing the same waiter keys: a…", path: "tarwin/decisions/gp/gp-001-fence-wait-queues-use-two-caller-owned-fixed-1e8a5846")
enum DecisionGP001FenceWaitQueuesUseTwoCaller1E8A5846 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Fence wait queues use two caller-owned fixed heaps sharing the same waiter keys: a minimum heap by timeline value for signaling order and a maximum heap by waiter QoS for donation, plus a bounded open-addressed ticket index using backward-shift deletion. Empty, power-of-two index storage at least twice the waiter capacity is part of object creation; malformed provisioning fails creation rather than falling back to a linear queue.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 22.2 requires a kernel wait queue keyed by fence value and QoS propagation but does not define its storage. The kernel ticket issuer makes keys unique and non-adversarial, so bounded open addressing gives constant-time expected exact cancellation while the heaps keep value and donation cost logarithmic or constant in live waiters. Fixed caller-owned storage preserves section 8.2's no-implicit-allocation rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1274, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
