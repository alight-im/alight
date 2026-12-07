import DocKit

/// DocKit conversion of `DV-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-072 — virtio-net scatter/gather transmit records are vector-list authoritative: when…", path: "tarwin/decisions/dv/dv-072-virtio-net-scatter-gather-transmit-records-are-vector-eae11387")
enum DecisionDV072VirtioNetScatterGatherTransmitRecordsEAE11387 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        virtio-net scatter/gather transmit records are vector-list authoritative: when `scatterVectors` is nonzero, `iova` must be zero, the pinned list is read once at exact 16-byte record addresses, every payload vector must be nonzero, in range, device-readable, outside the driver-owned virtio header, and sum exactly to the frame byte count, and the resulting virtio descriptor chain preserves the list order after the header. Receive postings never use scatter/gather in the single-buffer negotiation. Checksum placement is derived from a logical prefix gathered across fragment boundaries, never from the vector-list address or a fabricated contiguous frame.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §21.2 requires large sends to pin pages and transmit without copying, and the network wire format already carries a scatter-vector list, but does not say how a virtio-net driver resolves that list into device descriptors. Treating `iova` as authoritative anyway would make address zero an identity-DMA fallback or silently drop most of the frame; treating the list as the only payload representation preserves zero-copy behavior and exact DMA authority. Receive remains contiguous because this driver does not negotiate virtio-net mergeable receive buffers, so a scatter receive shape has no device contract.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1599, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
