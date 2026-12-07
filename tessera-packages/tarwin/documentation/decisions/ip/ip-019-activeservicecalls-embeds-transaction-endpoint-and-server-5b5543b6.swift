import DocKit

/// DocKit conversion of `IP-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-019 — ActiveServiceCalls embeds transaction, endpoint and server-thread hash chains plus a…", path: "tarwin/decisions/ip/ip-019-activeservicecalls-embeds-transaction-endpoint-and-server-5b5543b6")
enum DecisionIP019ActiveservicecallsEmbedsTransactionEndpointAndServer5B5543B6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ActiveServiceCalls` embeds transaction, endpoint and server-thread hash chains plus a free list in its fixed slots. Reservations are linked by exact Service/transaction before the direct switch, runtime cancellation chains are added only when a donation is installed, and clearing unlinks every chain before slot reuse. Deadline expiry remains a bounded slab scan because the owner's timer wheel, not the hot reply path, asks for due victims.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IP-008 fixes exactly-once ownership but not lookup representation. Section 16.4 makes reply part of a submicrosecond round trip and the repository performance rule forbids costs that grow with unrelated calls; the embedded-chain shape already proven for service waiters gives constant-time reservation, reply, peer-close and server-exit lookup without allocation or a side table.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1396, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
