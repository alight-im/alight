import DocKit

/// DocKit conversion of `NET-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-069 — A connection sends from views.", path: "tarwin/decisions/net/net-069-a-connection-sends-from-views-what-it-is-22e2c7b6")
enum DecisionNET069AConnectionSendsFromViewsWhat22E2C7B6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A connection sends from views. What it is given to send (`connect(…data:)`, `write`, `writeBuffered`, `enqueueOutput`, `sendMultipathControl(body:)`) is a `PacketBytes`, and each segment is handed to `emit` as a `PacketBytes` over the room it was written in, valid for the length of the call. A segment's payload is a `TcpPayload` (`tarwin-net/Sources/TarwinNet/TcpPath.swift`): the bytes where they already lie, in one piece (a write) or two (a run of the output ring or of the flight ring that crosses the ring's end). `TcpPath.writeSegment`, the DSS checksum and `TcpFlightRing.append` take it, so a first send copies the payload twice (into the flight ring and into the segment) and a retransmission, a persist probe and a Fast Open continuation once (ring to segment). A segment with payload is written into one room the connection keeps from segment to segment (`TcpSegmentScratch`, the growing form in `LegacyArrayForms.swift` until the connection takes that room from its owner); a segment without payload that carries only options the caller composes (resets with an MPTCP option, MPTCP control) is written into a `TcpHeaderSpace`, an IPv6 header and a full TCP header held inline. The answer to a crossed SYN is still the listener's array. The array forms (`emit: ([UInt8]) -> Bool`, `ArraySlice` payload) are an extension of `TcpConnection` in `LegacyArrayForms.swift` that views the array and copies each segment; the view forms that share a name with one are `@_disfavoredOverload`, so existing callers bind to the array form unchanged. The bytes on the wire are the same in both (`tests/TarwinNetTests/TcpSendViews.swift`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The kernel profile (AC-008, NET-036) allows no array. The array form made a new array for every segment, one for the payload of every send out of the output ring and one for every retransmission out of the flight ring. A ring's run is in two pieces at most, so two views describe any payload without copying it together. The room is taken out of the connection while a segment is written, so writing may read and change the connection without overlapping access.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Copy a two-piece run into scratch first (one more copy of every wrapped payload); give `emit` a writer to fill (every transmit path would have to compose segments); distinct names for the view forms instead of `@_disfavoredOverload` (every converted caller would be renamed again when the array forms go).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1972, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
