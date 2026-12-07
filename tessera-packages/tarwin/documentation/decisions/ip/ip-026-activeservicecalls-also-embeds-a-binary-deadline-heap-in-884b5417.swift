import DocKit

/// DocKit conversion of `IP-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-026 — ActiveServiceCalls also embeds a binary deadline heap in the same fixed slots, using…", path: "tarwin/decisions/ip/ip-026-activeservicecalls-also-embeds-a-binary-deadline-heap-in-884b5417")
enum DecisionIP026ActiveservicecallsAlsoEmbedsABinaryDeadline884B5417 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ActiveServiceCalls` also embeds a binary deadline heap in the same fixed slots, using the first heap entries as array metadata exactly as IP-020's asynchronous-call table does. Reservations are not heap elements; installation inserts the immutable donation deadline and every exactly-once clear removes it. `nextDeadline` and `expireNext` inspect only the heap root. This supersedes IP-019's deadline slab scan.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IP-019 left not-yet-due expiry checks proportional to table capacity, so a timer-wheel turn became slower as unrelated synchronous calls accumulated. Section 16.4 deadlines are immutable for the life of a call, making insertion/removal the only heap maintenance points; the embedded heap adds two fixed words per slot and no allocation while preserving exact one-at-a-time cancellation ownership.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1403, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
