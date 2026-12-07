import DocKit

/// DocKit conversion of `NET-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-074 — A listener takes segments and hands answers on as views, and reports token changes as they happen.", path: "tarwin/decisions/net/net-074-a-listener-takes-segments-and-hands-answers-on-d36af9df")
enum DecisionNET074AListenerTakesSegmentsAndHandsD36AF9DF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A listener takes segments and hands answers on as views, and reports token changes as they happen. `TcpListener.input` takes a `TcpArrival` (the parsed segment with its packet, NET-070) and `permit` is asked with it; every answer (a SYN/ACK, first or sent again, and a join rejection) is written into a `TcpHeaderSpace` held on the stack and handed to `emit` as a `PacketBytes` valid for the length of the call. The listener holds its local address as a `NetAddress`, reads the MPTCP option bodies and the Fast Open cookie in place, and gives the connection it creates for a SYN with a valid cookie the accepted prefix of the payload as a view of the packet. A token a half-open MP_CAPABLE handshake reserves or stops reserving is told to `multipathTokenChange`, a closure `input`, `pump` and `close` take, at the moment it changes; the pump passes its token registry, an object of its own, so nothing reaches the listener being changed. This replaces the array of token events the listener kept for the pump to drain. The array forms (`input` of a `TcpSegment`, `emit` of an array, the initializer with a byte-array address) are an extension in `LegacyArrayForms.swift` that views the array and copies each answer; the view forms that share a name are `@_disfavoredOverload`. `tests/TarwinNetTests/TcpListenerViews.swift` drives a handshake through the view form for both families, compares its answers with the array form's, and checks that a refused answer is offered again; `TcpListenerScale.swift` checks every reservation is reported once on admission and once on reset, expiry or close, and measures a segment's cost against the backlog.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The kernel profile (AC-008, NET-036) allows no array. The array form made an array for every SYN/ACK and reset, copied the SYN's payload and option bodies out of the packet, and grew an event array on every MPTCP handshake that the pump then copied out and emptied after each call. An answer of a listener has no payload, so an IPv6 header and a full TCP header (100 bytes) on the stack hold any of them. The registry the pump keeps is a separate object, so telling it directly is as safe as the deferred drain and needs no storage.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keep the event array in owner-supplied words (storage and a bound for something that need not be stored); return the changes from `input` (the result is already an enum that may carry a connection, and expiry can end many reservations in one call); give `emit` a writer to fill (every transmit path would compose the listener's answers).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1977, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
