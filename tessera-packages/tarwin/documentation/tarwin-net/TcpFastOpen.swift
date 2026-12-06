import DocKit

/// TCP Fast Open ownership, sequence-space and fallback contract.
@DocPage(title: "TCP Fast Open", path: "tarwin/net/tcp-fast-open")
enum TarwinNetTcpFastOpenGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        TCP Fast Open is not a socket-flag shortcut. It changes the ownership of sequence space before the three-way handshake completes: payload can occupy the SYN flight, the SYN/ACK can acknowledge a prefix of that payload, and payload the server does not acknowledge must become ordinary post-handshake data without changing the sequence numbers already assigned at send acceptance. Tarwin implements those behaviors in the transport core rather than by hiding retransmission in endpoint composition.
        """#)

        DocText("Cookie authority").docHeading(1).tocID("cookie-authority")

        DocText(#"""
        Fast Open cookies are server secrets, not portable session state. The authority owns a current HMAC-SHA256 key, one previous validation key and a monotonic lifetime. Its sixteen-byte cookie binds a strict expiry to the exact client IP address bytes. Rotation demotes the old key for validation only; expiry, not an unbounded key chain, bounds replay lifetime. Empty keys, unknown address-family lengths and expiry overflow fail closed.
        """#)

        DocText(#"""
        The cookie byte string is opaque to clients and to every relaying composition layer. A cookie received in a SYN/ACK is stored against exact remote wire identity — address family, every address bit and destination port — by endpoint composition and is never interpreted, trimmed or refreshed by transport. Port identity is part of the key so failure or policy at one service cannot poison another service on the same address. Tarwin's own sixteen-byte server cookie additionally exposes a plausible monotonic expiry hint; foreign cookies remain opaque and are bounded by cache memory rather than decoded. A request is represented distinctly from a cookie because the empty-cookie request and an absent option have different wire meaning.
        """#)

        DocText("Active open").docHeading(1).tocID("active-open")

        DocText(#"""
        An active Fast Open accepts an exact prefix of application payload before SYN-SENT. Sequence assignment still occurs when bytes enter the send ring, immediately after the SYN sequence unit. The accepted prefix travels once in the SYN and remains in the retransmission flight as SYN-plus-payload sequence space. Memory pressure caps acceptance exactly as ordinary send does; bytes not accepted are simply not yet owned by TCP.
        """#)

        DocText(#"""
        RFC 7413 forbids putting the payload on a retransmitted SYN. Tarwin therefore keeps the payload in sequence space but emits a dataless SYN while the SYN itself is unacknowledged. If the SYN/ACK acknowledges only the SYN, or only part of the payload, the surviving leading flight is retransmitted immediately after handshake completion as ordinary ACK data at its original sequence numbers. If the SYN/ACK acknowledges the payload, no fallback retransmission exists. This is the difference between loss recovery and duplicating application bytes.
        """#)

        DocText("Passive open").docHeading(1).tocID("passive-open")

        DocText(#"""
        Cookie validation and admission are listener and composition policy because they require the exact client address, backlog and service placement. Once a listener decides to accept SYN payload, the passive connection inserts it at the first payload sequence before emitting SYN/ACK. The acknowledgment number is therefore exact evidence: it acknowledges the contiguous prefix admitted by the receive ring, and the bytes are readable before the final ACK when composition exposes the connection.
        """#)

        DocText(#"""
        An invalid cookie, absent cookie or deliberately conservative backlog decision uses the ordinary passive-open path. SYN payload then consumes no receive sequence space in Tarwin's implementation, forcing the peer into RFC 7413 fallback. This conservative behavior is semantically safe because TCP SYN payload is not reliable until acknowledged; it is not a silent application-data loss.
        """#)

        DocText("Composition boundary").docHeading(1).tocID("composition-boundary")

        DocText(#"""
        The transport package supplies the wire codec, cookie authority and synchronized state-machine behavior. Listener promotion still owns the service decision: whether a valid Fast Open SYN creates a connection immediately, waits behind a bounded half-open policy or falls back conservatively. Endpoint composition owns the client cookie cache, application opt-in and any policy that disables Fast Open for privacy-sensitive or replay-sensitive services. The cache is `TcpFastOpenCookieTable` over owner-supplied fixed words: exact-key lookup is indexed, updates move a key to the newest end of FIFO eviction order, expired entries are removed when observed, and capacity eviction is explicit composition memory policy. The hosted worker owns one measured allocation for that table; kernel composition formats the same mechanism directly. Those choices are deliberately not global mechanism constants.
        """#)
    }
}
