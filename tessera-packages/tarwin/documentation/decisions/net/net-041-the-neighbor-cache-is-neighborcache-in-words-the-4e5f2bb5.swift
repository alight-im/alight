import DocKit

/// DocKit conversion of `NET-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-041 — The neighbor cache is NeighborCache, in words the owner supplies…", path: "tarwin/decisions/net/net-041-the-neighbor-cache-is-neighborcache-in-words-the-4e5f2bb5")
enum DecisionNET041TheNeighborCacheIsNeighborcacheIn4E5F2BB5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The neighbor cache is `NeighborCache`, in words the owner supplies (`storageWords(limit:)`), over the inline values `LinkAddress` (48 bits) and `NetAddress`; `NeighborLink` writes ARP and neighbor-discovery frames into the caller's `PacketWriter`. Nothing scans the cache: a neighbor is found through a keyed `FlowTable` (key from the owner's entropy; `NdRuntime(cacheKey:)`), every pending deadline (retransmission in INCOMPLETE and PROBE, expiry in REACHABLE, first probe in DELAY) is one arming in a `TimerHeap`, and STALE neighbors wait on a list in the order they went stale. A service pass is `startService(now:)` then `serviceNext(into:)` once per due probe. A lookup that would solicit, or a service step, given a writer with less room than `NeighborLink.frameBytes` changes nothing. Three behaviors differ from the array form it replaces: a service pass emits due probes in deadline order, not insertion order; a full cache gives up a resolution or probe round whose deadline passed only while it is the earliest deadline or behind expired REACHABLE ones (a due DELAY ahead of it is left for the service pass), then the neighbor stale longest rather than the stale one inserted first; a copy of the owning form `NeighborTable` (in `LegacyArrayForms.swift` with `NeighborInterface`, until the Ethernet link converts) names the same cache.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        NET-036: no allocation. The array form searched every entry on each egress lookup, each deadline query and each service pass, so a 4096-neighbor link paid a scan per packet; on-link senders choose the addresses resolved, hence the keyed index (NET-038's argument). RFC 4861 orders neither retransmissions among neighbors nor garbage collection; deadline order and longest-stale-first are what the heap and the list give without a scan, and the neighbor idle longest is the better one to lose.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        21.1, 8.2
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1944, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
