import DocKit

/// DocKit conversion of `NET-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-013 — Vectored UDP zero-copy groups every nonempty payload Buffer behind one kernel-owned…", path: "tarwin/decisions/net/net-013-vectored-udp-zero-copy-groups-every-nonempty-payload-6c58aa62")
enum DecisionNET013VectoredUdpZeroCopyGroupsEvery6C58AA62 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Vectored UDP zero-copy groups every nonempty payload Buffer behind one kernel-owned IP/UDP header in caller vector order. The payload checksum covers the logical concatenation, so an odd-length span's final byte pairs with the next nonempty span's first byte; empty spans carry no payload or pin. Compositions implement `pinTransmit` for gather DMA, while the older one-span contiguous primitive remains the default one-span delegate. Corked, oversize, tunneled and non-pinning sends use the copy or segmentation fallback.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.2 requires large sends to pin pages and transmit without copying, while LibTessera §15 endpoint sends are Buffer vectors and do not define a gather-pinning contract. Pinning every nonempty span preserves the vectored syscall semantics without materializing the datagram; correct odd-boundary checksum composition is required because UDP checksum words are defined over the byte stream, not each independent Buffer. The fallback boundary keeps copy semantics where pinning cannot represent the wire unit or user-space VPN tunnels require one contiguous inner packet.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 579, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
