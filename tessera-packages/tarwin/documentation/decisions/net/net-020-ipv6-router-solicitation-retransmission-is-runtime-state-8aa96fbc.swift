import DocKit

/// DocKit conversion of `NET-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-020 — IPv6 router-solicitation retransmission is runtime state, not caller policy.", path: "tarwin/decisions/net/net-020-ipv6-router-solicitation-retransmission-is-runtime-state-8aa96fbc")
enum DecisionNET020Ipv6RouterSolicitationRetransmissionIsRuntime8AA96FBC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        IPv6 router-solicitation retransmission is runtime state, not caller policy. Interface activation explicitly starts one exchange per interface epoch with a caller-selected random initial delay no greater than RFC 4861's one-second bound; at most three solicitations that the interface accepts are transmitted four seconds apart, any valid router advertisement ends the exchange, and exhaustion is terminal until a new interface epoch. Transmit-ring refusal does not consume the transmission budget, but retries only after the same interval so backpressure cannot spin the serialized network task.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.1 requires SLAAC and router advertisements in the kernel but does not assign RFC 4861 activation scheduling or define transient transmit failure. RFC 4861 fixes the one-second initial-delay bound, three-solicitation budget and four-second spacing. Keeping those counters and deadlines inside NdRuntime makes every caller implement the protocol once; entropy and activation timing remain composition inputs because the mechanism has neither an entropy source nor knowledge of link-up time. Counting only accepted transmissions avoids treating driver backpressure as network evidence, while delayed retry preserves bounded work when the ring stays full.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1553, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
