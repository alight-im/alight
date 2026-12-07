import DocKit

/// DocKit conversion of `IP-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-002 — Port.wait with max = 0 is InvalidArgument.", path: "tarwin/decisions/ip/ip-002-port-wait-with-max-0-is-invalidargument-c3c2051e")
enum DecisionIP002PortWaitWithMax0IsC3C2051E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Port.wait` with `max = 0` is `InvalidArgument`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The operation cannot satisfy “dequeues up to max” while blocking for at least one completion; returning zero would be indistinguishable from timeout.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 678, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
