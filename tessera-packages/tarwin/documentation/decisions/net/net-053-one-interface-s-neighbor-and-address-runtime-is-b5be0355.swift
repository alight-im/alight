import DocKit

/// DocKit conversion of `NET-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-053 — One interface's neighbor and address runtime is NeighborRuntime, a value over the…", path: "tarwin/decisions/net/net-053-one-interface-s-neighbor-and-address-runtime-is-b5be0355")
enum DecisionNET053OneInterfaceSNeighborAndAddressB5BE0355 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        One interface's neighbor and address runtime is `NeighborRuntime`, a value over the owner's `NeighborCache` and, on an IPv6 link, `RouterDiscoveryTable` (refused when the two are of different links). The router solicitation exchange (RFC 4861 §6.3.7: at most three, four seconds apart, after an initial delay of at most one second the owner draws) is four scalars held inline. Every frame it sends (probe, answer, duplicate detection probe, solicitation) is written into `scratch`, the owner's buffer of `frameBytes` bytes, and handed to `emit` before the call returns; with a smaller buffer nothing is sent and what was due stays due. A probe `emit` refuses reports `.unavailable` with its attempt spent, as a probe lost on the wire; a refused router solicitation is not counted but waits one interval. Routers and addresses are visited (`forEachRouter`, `forEachAddress`) instead of returned. `NdRuntime` in `LegacyArrayForms.swift` is the form owning the storage, over array frames.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.2 forbids allocation in kernel code, so the class holding a table, an optional table and arrays of frames becomes a value over storage sized once; a link holds at most 64 addresses, so the pass over them for a tentative one is bounded by a constant. Counting a refused probe as sent keeps the cache's attempt budget the only bound on resolution; not counting a refused solicitation keeps RFC 4861's three transmissions real ones, and the interval's wait keeps a full ring from spinning the pass.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        21.1, 8.2, 36
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1956, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
