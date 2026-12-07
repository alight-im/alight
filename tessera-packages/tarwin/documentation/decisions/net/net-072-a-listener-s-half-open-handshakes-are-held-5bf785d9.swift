import DocKit

/// DocKit conversion of `NET-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-072 — A listener's half-open handshakes are held by TcpHalfOpenTable…", path: "tarwin/decisions/net/net-072-a-listener-s-half-open-handshakes-are-held-5bf785d9")
enum DecisionNET072AListenerSHalfOpenHandshakes5BF785D9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A listener's half-open handshakes are held by `TcpHalfOpenTable` (`tarwin-net/Sources/TarwinNet/TcpHalfOpens.swift`, in the kernel profile) in words its owner supplies, sized by `storageWords(capacity:)`: each `TcpHalfOpen` (the path, the inline `TcpPeerSyn`, the SYN/ACK's numbers, the cookie to grant as `TcpOptionBytes`, the MPTCP responders) is copied as bytes into a record, beside a link record that chains it by expiry and, per retry level, by retry time, and names the peer it is indexed by. The index is open-addressed, at most half full, closed by backward-shift deletion and hashed with SipHash-1-3 (the one `FlowTable` uses) under a key the owner draws. A full table refuses a handshake; `move(into:)` carries every handshake into larger storage under the same names. The table also counts the MP_CAPABLE tokens its handshakes reserve. A half-open handshake holds no payload: a SYN whose Fast Open cookie is valid has its data accepted only when the listener can hand the connection on at once (`canPromote`); otherwise it is answered as an ordinary SYN, acknowledging the SYN alone (this replaces the payload NET-071 kept beside the half-open entry). `TcpHalfOpens` in `LegacyArrayForms.swift` is the growing form the listener uses until it takes storage and the key from its owner; it starts at four handshakes and doubles, and draws its key from the host's random source. Tests and the benchmark: `tests/TarwinNetTests/TcpHalfOpens.swift` (a handshake's find, change, retry move, retirement and admission cost the same among 16 others and among 65,536); the listener's own benchmark is `TcpListenerScale.swift`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The kernel profile (AC-008, NET-036) allows no array or dictionary, and the listener held an array of optional entries, a free list, a dictionary by peer, a dictionary of tokens and an array of payload per entry. The backlog is what a SYN flood fills, so its index must not be aimable: the dictionary was seeded per process, and the table keeps that property with a keyed hash. RFC 7413 section 4.2 lets a server fall back to the regular handshake at any time, and names resource limits as a reason; holding up to a window of unread data for each of up to 1,024 handshakes that cannot yet be accepted is such a limit, and the client sends the data again after the handshake.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keep the payload in a byte arena beside the table (storage for data no one can read yet, a second thing to grow, compact and bound); an unkeyed hash of the peer with chained collisions (a peer choosing addresses and ports makes every segment walk one chain); allocate the whole backlog when the listener is made (each listener would hold its full backlog's records from the start); index by the 4-tuple (a listener has one local port and, unless it is a wildcard, one address; the path is still compared whole before a segment is taken).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1975, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
