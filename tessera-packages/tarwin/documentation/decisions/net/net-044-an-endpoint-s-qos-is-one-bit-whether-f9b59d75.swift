import DocKit

/// DocKit conversion of `NET-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-044 — An endpoint's QoS is one bit, whether the thread that created it was in the Background…", path: "tarwin/decisions/net/net-044-an-endpoint-s-qos-is-one-bit-whether-f9b59d75")
enum DecisionNET044AnEndpointSQosIsOneF9B59D75 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An endpoint's QoS is one bit, whether the thread that created it was in the `Background` class, asked of the composition once in `Endpoint.create` (`EndpointCallContext.callerIsBackground`) and kept for the endpoint's lifetime; the class of a thread that later sends on it does not matter. Everything the endpoint sends carries the bit: datagrams, raw packets, a stream's segments, a listener's handshake replies. A stream a listener establishes sends under the listener's bit from its first reply, and the endpoint object an accept returns keeps that bit rather than taking the accepting thread's; a subflow joining a multipath session takes the session's. Kernel-originated packets (ICMP, resets for unclaimed segments, neighbor and group messages) are never `Background`. A link is congested, for this rule, from the moment its ring refuses a packet that is due until a dispatch finds nothing due (`InterfaceTxQueue.backlogged`); while it is, a `Background` packet is sent only when no other packet is due. The caller's `congested` argument remains for congestion learned elsewhere.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        21.5 names two behaviors, creation-time QoS and yielding on congested links, and leaves the classes other than `Background` without any stated effect, so one bit carries everything the section requires. The stream exists and has been answering before any thread accepts it, so the listener is the only creator its early traffic can have, and changing class at accept would reorder one flow's packets around its own earlier ones for no stated gain; application attribution already follows the listener (NET-027). Congestion was a flag every caller had to supply and none had a source for; a refused publication is the queue's own evidence that more is due than the link takes.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        21.5
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1947, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
