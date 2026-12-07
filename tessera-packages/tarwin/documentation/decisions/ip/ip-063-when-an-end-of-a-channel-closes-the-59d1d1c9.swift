import DocKit

/// DocKit conversion of `IP-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-063 — When an end of a channel closes, the service bound to that end is torn down and…", path: "tarwin/decisions/ip/ip-063-when-an-end-of-a-channel-closes-the-59d1d1c9")
enum DecisionIP063WhenAnEndOfAChannel59D1D1C9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        When an end of a channel closes, the service bound to that end is torn down and unbound, and the service bound to the other end loses its parked receivers and its donated calls (their callers fail with PeerClosed) but stays bound for requests still queued. The teardown is carried by one work record per binding, addressed to one CPU at a time: the closing CPU does its share, reads from the two directories which CPUs still hold receivers or donations, and passes the record to one of them (IP-070); that CPU is sent the service notification, does its share in `runWork` and passes it on, and the last one unbinds. The same record and notification wake a receiver parked on another CPU for a queued request (IP-049). The notification carries nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A parked receiver and a donation can only be undone by the CPU that holds them. One record per binding needs no allocation and no queue that can fill, and the cost of a close is the number of CPUs that hold something of that service, whatever else is bound.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1793, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
