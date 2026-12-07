import DocKit

/// DocKit conversion of `DV-141` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-141 — Virtio-net multi-queue composition is a validated plan plus an establishment ordering…", path: "tarwin/decisions/dv/dv-141-virtio-net-multi-queue-composition-is-a-validated-d4f0d884")
enum DecisionDV141VirtioNetMultiQueueCompositionIsD4F0D884 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Virtio-net multi-queue composition is a validated plan plus an establishment ordering in front of `NetQueuePairSteering`: `NetQueueIndex` is the exact §5.1.2 arithmetic (zero-based pair `p` at receive virtqueue `2p` and transmit `2p+1`, controlq at `2N` where N is the device maximum `max_virtqueue_pairs`, never the count in use), and `NetMultiQueue` refuses a plan whose chosen pair count is zero, above the device maximum, above the composition's 32-pair tracking ceiling, or above one without a control queue in the negotiation. Activation is impossible until every chosen pair's receive and transmit virtqueues and the control queue are individually recorded configured, implementing §5.1.6.5.6.1's first driver requirement ("The driver MUST configure the virtqueues before enabling them"); a placement the plan never permitted opens no transmit queues, and a queue outside the chosen set is never open because the composition built no such queue. The tracking ceiling is 32 pairs in one 64-bit establishment record. `VirtioNetMultiQueue` is the ring-pair service above that plan: a Tarwin ring record's queue word selects the zero-based pair and its direction the receive or transmit owner, receive postings admit once that pair's receive virtqueue is established, and transmit admission follows the steering in force intersected with an acknowledged RSS `max_tx_vq` ceiling. RSS admission requires every chosen receive lane to be established and every indirection or unclassified target to be inside the chosen set. One control command of either kind is outstanding at a time, malformed evidence in any lane or control completion closes the whole device, and restart replaces every lane under a strictly newer epoch with establishment and steering returned to the negotiated shape.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §21.4 requires one network ring pair per hardware queue and virtio makes the pair count, the queue interleaving and the configure-before-enable ordering contractual, but leaves how many exposed pairs to use and how establishment is proven to the driver. A plan object that cannot express unvalidated counts keeps partial multi-queue activation unrepresentable: the failure mode of guessing is either stranding device parallelism or steering flows to queues nobody built. The ceiling is a composition choice, not device evidence — one ring pair per hardware queue on reference machines never approaches 32 — and recording establishment in one fixed record keeps activation constant-cost however many queues exist. `NetMultiQueueTests` covers exact index arithmetic including the control index's independence of the count in use, plan refusal cases, activation gating across partial establishment, the specification's transmit ordering across placement, refusal and malformed completion, single-pair non-activation and full-ceiling establishment; `NetServiceMultiQueueTests` covers pair/direction routing, establishment gating, RSS acknowledgement ordering, whole-device failure and epoch restart.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2952, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
