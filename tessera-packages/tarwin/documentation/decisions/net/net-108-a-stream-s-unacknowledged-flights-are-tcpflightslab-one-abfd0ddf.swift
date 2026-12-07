import DocKit

/// DocKit conversion of `NET-108` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-108 — A stream's unacknowledged flights are TcpFlightSlab: one TcpFlightRing whose record…", path: "tarwin/decisions/net/net-108-a-stream-s-unacknowledged-flights-are-tcpflightslab-one-abfd0ddf")
enum DecisionNET108AStreamSUnacknowledgedFlightsAreABFD0DDF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A stream's unacknowledged flights are `TcpFlightSlab`: one `TcpFlightRing` whose record storage is fixed at connection creation at the layout's 128 records and whose owned payload byte storage is fixed at the endpoint-standard initial send budget. A full record ring is transport backpressure probed before first-transmission publication, so a refusal commits no sequence space and ordinary and TSO emissions are both atomic at that boundary; acknowledgments free records, and `writableBytes` and TSO emission both account for the records still free, so readiness remains exactly what a write would accept. The growing `TcpFlightQueue` is retired.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21's reliable stream must hold unacknowledged payload for retransmission, but a growing flight queue would be an allocation point in the kernel profile. Fixed slab storage makes the send memory exact without hidden allocation, probing before publication preserves sequence-space atomicity, and treating a full ring as backpressure rather than failure preserves progress because acknowledging what is already in flight frees the records a later emission needs.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 242, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
