import DocKit

/// DocKit conversion of `NET-093` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-093 — The transmit bridge itself is TxBridge (tarwin-net/Sources/TarwinNet/TxBridge.swift…", path: "tarwin/decisions/net/net-093-the-transmit-bridge-itself-is-txbridge-tarwin-net-17f796df")
enum DecisionNET093TheTransmitBridgeItselfIsTxbridge17F796DF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The transmit bridge itself is `TxBridge` (`tarwin-net/Sources/TarwinNet/TxBridge.swift`, compiled by `check-kernel-profile.sh`), a noncopyable value over owner-supplied queue slabs, frame-pool bytes, free-slot words and `TxPinTable` storage. Copy publication takes a `PacketBytes` view and copies it once into the pool; referenced publication takes only the inline `TxPacket` and caller pin. Referenced pins have no stored release closure: completion, recovery and removal report the external pin and disposition through the synchronous release argument of the operation that caused it. Scatter drains use `UnsafeBufferPointer<NetDmaVector>` rather than arrays and validate that the vectors' lengths sum exactly to the queued frame before transmission. The hosted `NetTxBridge` remains the allocating owner and compatibility surface until the worker converts.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.5 requires the interface transmit queue on the kernel fast path, while the kernel profile (AC-008, NET-036) allows no allocation, class box, free-slot array or release-closure dictionary. Owner-supplied storage makes queue, pool and pin capacity explicit and fixed. Keeping release ownership outside the bridge follows NET-092: the table names the pin, while the composition that knows how to unpin caller memory keeps that authority. `TxBridgeTests` covers copy and referenced round trips, pool backpressure and reuse, duplicate-pin refusal, malformed scatter validation, TSO fair-queue cost, removal release and a scale benchmark showing due copy dispatch cost does not grow with 1024 unrelated future packets.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1993, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
