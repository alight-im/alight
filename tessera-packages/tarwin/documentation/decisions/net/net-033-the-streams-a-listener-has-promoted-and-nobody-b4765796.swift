import DocKit

/// DocKit conversion of `NET-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-033 — The streams a listener has promoted and nobody has accepted form the worker's accept…", path: "tarwin/decisions/net/net-033-the-streams-a-listener-has-promoted-and-nobody-b4765796")
enum DecisionNET033TheStreamsAListenerHasPromotedB4765796 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The streams a listener has promoted and nobody has accepted form the worker's accept queue: one arrival-ordered list threaded per listener (`AcceptQueue`), so accept, the listener's readable signal, revocation and close reach a listener's streams without visiting any other listener's. The backlog given to `listen` bounds that queue as well as the half-open records: a completing ACK that would exceed it is ignored and its half-open record kept, so the client's retransmission completes once an accept makes room. Destroying a listening endpoint resets every stream still in its queue (one RST each; a multipath stream's session and subflows end with it) and removes them; accepted streams are unaffected.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §21.2 names listen and accept but not the queue between them. Unbounded, a peer completing handshakes faster than the application accepts grows kernel memory without limit; holding the handshake instead of resetting lets a slow accepter recover (the behavior of Linux with `tcp_abort_on_overflow` off). A stream nobody can ever accept must not outlive its listener: its peer would otherwise send into a connection no endpoint names.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1936, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
