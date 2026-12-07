import DocKit

/// DocKit conversion of `NET-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-071 — What a listener or a crossed open keeps of the peer's SYN is one inline value, and its…", path: "tarwin/decisions/net/net-071-what-a-listener-or-a-crossed-open-keeps-c8c71ec5")
enum DecisionNET071WhatAListenerOrACrossedC8C71EC5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        What a listener or a crossed open keeps of the peer's SYN is one inline value, and its answer is written through a writer (`tarwin-net/Sources/TarwinNet/TcpPeerSyn.swift`, in the kernel profile). `TcpOptionBytes` holds the body of one option or a Fast Open cookie in forty inline bytes, the most a TCP header has for all its options, and refuses more. `TcpPeerSyn` is made from a `TcpArrival` and holds the sequence number, window, MSS, scale, timestamp, ECN field and mark, the MP_CAPABLE and MP_JOIN bodies and the cookie; it no longer holds the SYN's payload, only its length, and a listener keeps the payload a Fast Open SYN was accepted with beside its half-open entry and hands it to `TcpConnection.init(accepted:)` as a view. `writeReply` puts the SYN/ACK's options together in a `TcpOptionSpace` and writes the segment whole or not at all. Where the spec and the RFCs are silent on which option gives way when the answer's options pass forty bytes (base options 21 with timestamps, AccECN 11, MP_CAPABLE 12 or MP_JOIN 16, cookie 18), the AccECN option is left out first, then the cookie; the MPTCP option always fits beside the base options and is never dropped. The client's cookie (`TcpFastOpenStart.cookie`, `fastOpenCookieReceived`) is a `TcpOptionBytes`. The array forms (`reply`, `TcpPeerSyn(TcpSegment)`, `.cookie([UInt8])`, `bytes`) are extensions in `LegacyArrayForms.swift`. Tests: `tests/TarwinNetTests/TcpPeerSyn.swift`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The kernel profile (AC-008, NET-036) allows no array, and the SYN kept three and its answer was built as one. The array form added the AccECN option whenever it alone fitted and then appended the MPTCP option regardless, so a listener for Prague with MPTCP answering a SYN with timestamps, SACK and window scaling composed, by its arithmetic, 44 bytes of options, which the path's precondition refuses by stopping (found by reading the code; the new form's test covers the case). AccECN works without its option (RFC 9768 section 3.2.3: the ACE field carries the feedback, and the handshake is negotiated in the flags), and a server that sends no cookie leaves the client to a regular handshake (RFC 7413 section 4.1.2), while a SYN/ACK without MP_CAPABLE or MP_JOIN ends multipath for the connection or refuses the subflow.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Drop the MPTCP option when room runs out (the connection falls back for its whole life to save an optimization); drop the timestamp or SACK-permitted option (they cannot be negotiated later, and PAWS and loss recovery depend on them); keep the payload in `TcpPeerSyn` as a view (it would outlive the packet in a half-open entry).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1974, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
