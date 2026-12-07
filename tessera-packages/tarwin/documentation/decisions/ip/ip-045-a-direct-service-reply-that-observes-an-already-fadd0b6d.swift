import DocKit

/// DocKit conversion of `IP-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-045 — A direct-service reply that observes an already expired deadline or closed transport is…", path: "tarwin/decisions/ip/ip-045-a-direct-service-reply-that-observes-an-already-fadd0b6d")
enum DecisionIP045ADirectServiceReplyThatObservesFADD0B6D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A direct-service reply that observes an already expired deadline or closed transport is only a late reply: it neither publishes nor consumes the donation. The call remains live for the deadline or peer-close drain, which revokes the loan and produces the terminal completion as the exactly-once winner.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.5 makes caller-deadline expiry and peer death cancellation events, while IP-008 makes the active-call table their sole exactly-once owner. Letting the losing reply path transition the call either steals the victim from that drain or drops the completion entirely; leaving ownership untouched preserves the required race outcome without delaying a successful reply that arrives before the deadline or close.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1531, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
