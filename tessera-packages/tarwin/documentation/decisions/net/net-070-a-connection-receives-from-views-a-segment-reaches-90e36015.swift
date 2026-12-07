import DocKit

/// DocKit conversion of `NET-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-070 — A connection receives from views.", path: "tarwin/decisions/net/net-070-a-connection-receives-from-views-a-segment-reaches-90e36015")
enum DecisionNET070AConnectionReceivesFromViewsA90E36015 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A connection receives from views. A segment reaches it as a `TcpArrival` (`tarwin-net/Sources/TarwinNet/TcpSegment.swift`): the parsed `TcpWireSegment` with the packet it was parsed from, so the payload and the bodies of the MPTCP options and of the Fast Open cookie are `PacketBytes` over the packet, valid for the length of the call. Making one checks that every range the segment names lies in the packet and refuses otherwise, so a segment paired with a packet it was not parsed from is never read out of bounds. `input`, the handshake, the DSS path and the receive window take the payload where it lies and copy it once, into the receive ring (or, with MPTCP, into the receive plane); the MPTCP handshake, join and DSS decoders read option bodies in place; the SACK blocks and MPTCP options are walked by index in the inline `TcpWireOptions`. `read` and `peek` show the reader the received bytes as `PacketBytes` over the ring, in the two pieces of a run that crosses its end. The checksum of a mapping that spans segments is summed over the ring's readable bytes in place (`TcpReassembly.withReadable`, which shows the two pieces) instead of over a copy. The array forms (`input(TcpSegment…)`, `read`/`peek` with `ArraySlice`) are an extension of `TcpConnection` in `LegacyArrayForms.swift`: `TcpSegment` keeps the packet and wire segment it was parsed from and enters through the view form with no further copy, and the readers copy each piece; the view forms are `@_disfavoredOverload`. The endpoint's scatter copy, the worker's stream read and peek and the MPTCP pipe read the view forms. The Fast Open cookie the connection keeps, the peer's crossed SYN (`TcpPeerSyn`) and the events drained for the session are still copied to arrays. Both forms deliver the same bytes and send the same segments (`tests/TarwinNetTests/TcpReceiveViews.swift`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The kernel profile (AC-008, NET-036) allows no array. The array `TcpSegment` copied the payload and every option body out of the packet before the connection looked at them, and a spanning mapping's checksum copied the mapped bytes out of the ring; the bytes are already in the packet and in the ring. Keeping the packet beside the parsed segment makes the pairing a checked value instead of a convention each caller upholds.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Pass the segment and its packet as two parameters (nothing ties them, and every helper would take both); have the connection parse the packet itself (the pump and the listener already parse to find the connection, so the segment would be parsed twice); copy option bodies into inline storage in `TcpWireSegment` (forty more bytes copied per segment for bodies most segments never read).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1973, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
