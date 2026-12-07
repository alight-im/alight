import DocKit

/// DocKit conversion of `FZ-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-025 — The NAT harness (tvmm-nat) plays both sides of TvmmNat: the guest, whose frames are the…", path: "tarwin/decisions/fz/fz-025-the-nat-harness-tvmm-nat-plays-both-sides-4f5b954f")
enum DecisionFZ025TheNatHarnessTvmmNatPlays4F5B954F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The NAT harness (`tvmm-nat`) plays both sides of `TvmmNat`: the guest, whose frames are the input, and the host, by implementing `TvmmNatSockets` itself, so every connect, send, read, close and datagram the engine makes is judged as it happens, and every frame the engine gives the guest is judged against what the guest sent and what the host's sockets supplied. Stream bytes are a function of their place in the stream (the guest's of its connection and offset, the host's of its socket and offset), so retransmitted, overlapping and reordered segments are judged without a reference TCP: a byte is right or wrong where it stands. Where a destination leads is decided by a reference written from VM-048 and RFC 1122, not from the engine's tables; lease replies are judged against RFC 2131 and a request the RFC gives no one meaning accepts any reply. Properties of liveness (a sound open is connected, a sound request is answered, acknowledged bytes reach the host) are asserted only for operations that begin with the engine's frame queue empty and never under a host socket limit, since the engine may drop frames at its queue bound. Buffers shorter than 55 bytes are not offered to `receiveFrame`: with one, the engine does not return (see Open findings), and a harness that hangs judges nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        VM-048 makes the NAT the only path between a guest and the host's network, and section 5.1 puts the guest outside the VMM's trust while the host's sockets may fail at any call; an oracle that needed its own TCP would be a second implementation to debug, and one that copied the engine's routing would agree with its defects. Position-determined bytes make content, ordering and duplication one check.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        A reference TCP endpoint for the guest: a second state machine whose disagreements would mostly be its own. Random payloads compared through a log of what was sent: cannot judge a retransmission that overlaps two sends. Asserting liveness for every operation: false failures whenever the 256-frame queue bound drops an answer.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2427, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
