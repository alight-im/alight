import DocKit

/// DocKit conversion of `NET-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-063 — The segments a stream has sent and holds until they are acknowledged are TcpFlightRing…", path: "tarwin/decisions/net/net-063-the-segments-a-stream-has-sent-and-holds-f54f8de3")
enum DecisionNET063TheSegmentsAStreamHasSentF54F8DE3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The segments a stream has sent and holds until they are acknowledged are `TcpFlightRing` (`tarwin-net/Sources/TarwinNet/TcpFlights.swift`, compiled by `check-kernel-profile.sh`): a ring of ten-word records in order of sequence number (sequence, flags, state, retries; timestamp; deadline; first and last send times; delivery count at first send; payload length; owned position or source offset; source; links), the owned payload in a byte ring, both in storage the owner supplies. `append` of a flight no record or no byte room is free for answers false and changes nothing. The header counts the sequence space outstanding (flights neither selectively acknowledged nor lost), the payload bytes held and the lost flights, so the congestion controller's in-flight figure and the question whether payload is unacknowledged read one word. Flights do not overlap and are ordered, so `index(ofSequence:)` and `acknowledgeSelectively(left:right:each:)` bisect to the first flight concerned; the latter passes each newly covered flight to the caller before marking it. The outstanding flights form a doubly linked list in order of last send time (a flight sent again moves to the tail; insertion walks from the tail, which is where a time that never runs backward lands); `markLost` walks it from the oldest and stops at the first flight sent after the delivered one or not yet overdue (RFC 8985 section 6.2), because every later flight was sent no earlier; beyond the flights it marks it reads at most those sent at the same instant as the delivered one. `firstLost(from:)` answers from the count of lost flights and a lower bound on the first. `trimFirst` drops acknowledged bytes from the front of the oldest flight; `adopt(source, read:)` replaces the ranges of one source with owned copies in place as NET-062 does (shared `slideRingBytes`), refusing before reading when they do not fit and restoring the bytes on a failed read. `TcpFlightQueue` (`LegacyArrayForms.swift`) owns and doubles the storage for the unconverted connection and gives it back when a quarter or less is in use. The connection's congestion response to loss by time now follows the marking of all lost flights instead of the first; the response does not read the flights, so the outcome is the same.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        AC-008, NET-036 and the rule that no operation costs more as its data grows: the connection held flights in an array, removed the oldest by shifting the rest, and on every acknowledgment scanned all of them for the in-flight count, for each selective acknowledgment block, for loss by time and for flights to send again; with a window of tens of thousands of segments each acknowledgment cost the whole window. The benchmark in `tests/TarwinNetTests/TcpFlightRing.swift` runs one acknowledgment round at 64 and at 32,768 flights and requires the same cost. Carving the flights out of the 3,500-line connection first lets the connection be converted against storage it takes from its owner.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        A balanced tree keyed by send time: the list is enough because send times only grow, and it needs two half-words per record. Keeping a separate list of lost flights: retransmission wants them in sequence order, which a count and a lower bound over the ring give without more links. Leaving selectively acknowledged flights in the send-order list: loss by time would then walk every flight a receiver has already acknowledged.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1966, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
