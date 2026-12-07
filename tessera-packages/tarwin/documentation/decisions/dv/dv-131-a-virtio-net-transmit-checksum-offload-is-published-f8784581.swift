import DocKit

/// DocKit conversion of `DV-131` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-131 — A virtio-net transmit checksum offload is published only when the frame's fixed header…", path: "tarwin/decisions/dv/dv-131-a-virtio-net-transmit-checksum-offload-is-published-f8784581")
enum DecisionDV131AVirtioNetTransmitChecksumOffloadF8784581 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A virtio-net transmit checksum offload is published only when the frame's fixed header evidence proves the partial-checksum contract, not merely when a checksum position can be parsed: the Ethernet frame ends exactly at the IP packet, IPv4's header checksum verifies, IPv4 or IPv6 payload length evidence matches the frame exactly, UDP's length is exact, and the transport checksum field is the fully folded but uncomplemented pseudo-header seed in either one's-complement zero representation. The validation reads only header bytes through the same logical contiguous or scatter cursor; payload is never scanned.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §21.4 requires checksum offload and NET-064 defines the checksum field as the pseudo-header seed when an interface finishes it, but the virtio specification also makes validation of the checksum position and preceding header checksums a driver requirement before NEEDS_CSUM. A placement parser alone cannot distinguish a valid seed from a complete checksum, corrupt evidence or bytes outside the IP packet, so fail-closed fixed-header validation is the smallest honest boundary. `NetServiceTests` corrupts the seed, IPv4 checksum, UDP length and frame-end evidence and proves valid TCP and UDP requests still pass without scanning payload.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2853, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
