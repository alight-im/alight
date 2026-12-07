import DocKit

/// DocKit conversion of `NET-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-068 — A connection puts every segment together through a PacketWriter…", path: "tarwin/decisions/net/net-068-a-connection-puts-every-segment-together-through-a-94949825")
enum DecisionNET068AConnectionPutsEverySegmentTogether94949825 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A connection puts every segment together through a `PacketWriter`: `TcpConnection.writePacket` builds the options in a `TcpOptionSpace` (`tarwin-net/Sources/TarwinNet/TcpOptionSpace.swift`, compiled by `check-kernel-profile.sh`), the forty bytes of a TCP header's options held inline, and hands them with the payload to `TcpPath.writeSegment`. `writeMultipathOption` puts an MPTCP option's body together apart from the segment's options, so an option that does not exist is told from one that does not fit and neither moves the cursor; `placeMultipathOption` gives up the options written after the timestamps when an MPTCP option would pass the segment's limit, writes a handshake option regardless (up to the header's forty bytes) and leaves a mapping out. The checksum of a mapping whose segment carries only part of it (a partial retransmission) is summed over the flight ring's payload in place, in its two pieces when it crosses the ring's end. Whether a segment carries the first-data MP_CAPABLE is asked with the same writer. Resets and MPTCP control segments are written the same way. The bytes on the wire are those of the array form it replaces. `packet` remains as the one array a segment is written into until the connection takes its storage from its owner.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The kernel profile (AC-008, NET-036) allows no array, and the array form made one for every option of every segment and copied a whole flight to checksum a partial retransmission. Forty bytes is the most a header carries (RFC 9293 §3.1), so the room is a value on the stack. Building the body apart keeps a refused option from leaving a kind and length behind.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keep arrays behind `LegacyArrayForms.swift` (the connection could never be compiled for the kernel); write options straight into the packet after a header of unknown length (the header would have to move, or every option be sized before it is written); copy the flight's payload out to checksum it (an allocation, and a copy the size of the mapping, on a retransmission).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1971, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
