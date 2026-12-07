import DocKit

/// DocKit conversion of `OB-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-061 — Network I/O reaches the trace rings through a tap on the network worker's packet-filter…", path: "tarwin/decisions/ob/ob-061-network-i-o-reaches-the-trace-rings-through-ecbba5f1")
enum DecisionOB061NetworkIOReachesTheTraceECBBA5F1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Network I/O reaches the trace rings through a tap on the network worker's packet-filter site: `NetWorker.attachNetworkTrace(direction:observer:cpu:)` attaches a pass-through handler under a reserved token (`UInt64.max` ingress, `UInt64.max - 1` egress; hook point identifiers are directory positions and never reach them), and `detachNetworkTrace` removes it. The tap is kept behind every packet filter of its direction (`attachPacketProbe` re-seats it), so a record means the packet passed the filters: a dropped packet and one redirected into a tunnel are not I/O of the interface. A probe's mark verdict passes the packet and ends the worker's chain, so `attachPacketProbe`'s handler records that packet itself. The trace service's composition attaches the taps when it enables the network trace kind and detaches them when it disables it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The worker hands packets only to attached filter handlers, and its unfiltered paths (zero-copy stream send, the batched egress path) are taken only while no handler is attached, so a permanent tap would cost every interface those paths; attaching with the trace kind keeps an untraced interface free. Recording after the filters gives one meaning in both directions and makes the record count equal what the driver was handed and what the stack accepted.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 451, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
