import DocKit

/// DocKit conversion of `NET-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-043 — A packet-filter invocation's PacketFilterContext holds a PacketBytes view of the frame…", path: "tarwin/decisions/net/net-043-a-packet-filter-invocation-s-packetfiltercontext-holds-a-0802a8cc")
enum DecisionNET043APacketFilterInvocationSPacketfiltercontext0802A8CC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A packet-filter invocation's `PacketFilterContext` holds a `PacketBytes` view of the frame where it lies, and `packetFilterFacts` reads the protocol and the flow's addresses from that view into inline `NetAddress` values; the hook hit copies and allocates nothing. The view is good for the handler call only, so the context is no longer `Equatable` or `Sendable`: a handler keeps the scalars it read, never the context. The worker, which still holds frames as arrays, opens the view around the chain.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec gives a filter a scalar context plus bounded packet access (27.3) and forbids allocation on the packet path (8.2); a context owning a copy of the frame was neither needed nor allowed there.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        21.3, 27.3, 8.2
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1946, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
