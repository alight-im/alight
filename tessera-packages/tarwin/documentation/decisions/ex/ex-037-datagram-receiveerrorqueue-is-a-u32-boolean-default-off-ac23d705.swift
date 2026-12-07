import DocKit

/// DocKit conversion of `EX-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-037 — Datagram ReceiveErrorQueue is a u32 boolean, default off.", path: "tarwin/decisions/ex/ex-037-datagram-receiveerrorqueue-is-a-u32-boolean-default-off-ac23d705")
enum DecisionEX037DatagramReceiveerrorqueueIsAU32BooleanAC23D705 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Datagram ReceiveErrorQueue is a u32 boolean, default off. Fatal UDP ICMP errors (protocol unreachable, port unreachable and administratively prohibited) surface once at the next operation even while off; network/host unreachables, time-exceeded and family-specific transient unreachable subcodes are extended errors recorded only while enabled; family-specific fatal unreachable subcodes remain fatal. Disabling purges a queued transient error but never a fatal one. Fragmentation-needed remains PMTU/soft state rather than Unreachable because the endpoint surface has no extended-error representation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.2/§15.3 name the option but define no semantics beyond u32 shape. RFC 1122 supplies the fatal/transient ICMP classification; Linux UDP supplies the compatibility behavior: fatal errors are always reported, while IP_RECVERR opts into transient extended errors and disabling purges that queue.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 719, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
