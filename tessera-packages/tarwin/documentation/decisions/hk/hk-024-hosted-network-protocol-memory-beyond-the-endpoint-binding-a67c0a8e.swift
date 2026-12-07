import DocKit

/// DocKit conversion of `HK-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-024 — Hosted network protocol memory beyond the endpoint binding record is not charged in…", path: "tarwin/decisions/hk/hk-024-hosted-network-protocol-memory-beyond-the-endpoint-binding-a67c0a8e")
enum DecisionHK024HostedNetworkProtocolMemoryBeyondTheA67C0A8E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted network protocol memory beyond the endpoint binding record is not charged in this sweep, and the boundary is exact rather than a gap. Stream and listener shells are fixed-size `TcpConnection` and `TcpListener` records, but they live inside class boxes whose instance size is runtime container detail; datagram mailboxes, listener boxes and connection-table slots are class instances with no exact record stride; pending-accept, draining, session, reassembly and traffic-buffer memory is either container implementation detail or dynamic in size. Charging any of it exactly requires the network lane to hold protocol records in exact fixed-layout storage or expose a byte-exact dynamic audit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 includes kernel memory in process footprint, but every charge in HK-004 through HK-023 is an exact record stride whose occupancy a live process controls end to end. Class-boxed protocol storage has no compile-time exact stride, and charging container approximations or struct content while the dominant traffic-driven buffers escape would repeat the creator-owner style of false accounting the sweep exists to remove, now as size rather than ownership error. The honest settlement mirrors HK-021: the memory lane does not invent foreign storage layout, and this category stays open for a network-lane exactness pass rather than closing falsely.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1007, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
