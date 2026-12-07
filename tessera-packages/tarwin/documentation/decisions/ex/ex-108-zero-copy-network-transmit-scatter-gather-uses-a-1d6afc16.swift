import DocKit

/// DocKit conversion of `EX-108` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-108 — Zero-copy network transmit scatter/gather uses a pinned list of 16-byte DMA vectors…", path: "tarwin/decisions/ex/ex-108-zero-copy-network-transmit-scatter-gather-uses-a-1d6afc16")
enum DecisionEX108ZeroCopyNetworkTransmitScatterGather1D6AFC16 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Zero-copy network transmit scatter/gather uses a pinned list of 16-byte DMA vectors (u64 IOVA, u32 bytes, u32 zero), exactly the block protocol's vector shape. In network ring entries the list IOVA and vector count occupy words 11-13; both zero remains the legacy contiguous IOVA encoding, nonzero requires an 8-aligned nonzero list and at most 65536 vectors, and the driver validates that vector lengths sum exactly to the frame byte count. The transmit queue pins and maps the vector-list memory while the caller pin retains the grouped payload mappings until completion.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.5 gives only one IOVA+length network ring entry and §21.2 requires large sends to pin pages rather than copy, but it does not define network scatter/gather. Reusing the existing block DMA-vector shape is the narrowest mechanism that preserves one fixed-size descriptor, explicit validation, fair queueing and pin lifetime without copying payload bytes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 898, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
