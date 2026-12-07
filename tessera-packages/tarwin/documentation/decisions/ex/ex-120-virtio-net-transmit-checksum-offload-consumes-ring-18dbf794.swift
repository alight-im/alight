import DocKit

/// DocKit conversion of `EX-120` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-120 — Virtio-net transmit checksum offload consumes ring checksum bit 1 only when the driver…", path: "tarwin/decisions/ex/ex-120-virtio-net-transmit-checksum-offload-consumes-ring-18dbf794")
enum DecisionEX120VirtioNetTransmitChecksumOffloadConsumes18DBF794 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Virtio-net transmit checksum offload consumes ring checksum bit 1 only when the driver negotiated VIRTIO_NET_F_CSUM and can derive an exact transport checksum placement from the frame prefix. The translation accepts simple unfragmented IPv4 and extension-free IPv6 TCP/UDP shapes, writes NEEDS_CSUM plus little-endian csum_start/csum_offset in the twelve-byte virtio header, and rejects segmentation bits, fragmented datagrams, VLAN/IPv6-extension shapes and unreadable or malformed frames rather than silently dropping offload metadata.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A silently dropped checksum request emits a partial checksum, and a silently dropped segmentation request emits an oversized frame; both corrupt the ring contract. Virtio requires byte offsets that the Tarwin ring does not carry, so deriving them from the actual egress header is the narrow truthful translation for the shapes the current stack emits. The extension/VLAN boundary is explicit instead of pretending universal offload coverage.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 910, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
