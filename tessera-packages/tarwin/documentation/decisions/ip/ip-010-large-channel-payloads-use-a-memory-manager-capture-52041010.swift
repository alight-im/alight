import DocKit

/// DocKit conversion of `IP-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-010 — Large channel payloads use a memory-manager capture boundary rather than IPC-owned page…", path: "tarwin/decisions/ip/ip-010-large-channel-payloads-use-a-memory-manager-capture-52041010")
enum DecisionIP010LargeChannelPayloadsUseAMemory52041010 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Large channel payloads use a memory-manager capture boundary rather than IPC-owned page references: for a page-aligned message of at least 16 KiB, composition calls `ChannelQueue.writeCopyOnWrite` before making any kernel payload copy. The memory manager returns a nonzero kernel-private token for a copy-on-write snapshot of the user pages, reads exactly the queued byte count into the pinned receiver buffer, and releases the token exactly once after read or receiver teardown. The tokens occupy caller-supplied per-message slots, the snapshot's bytes still count against the channel's logical byte quota, and only the circular kernel-copy occupancy is bypassed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.1 requires copy-on-write page transfer for large aligned channel messages but does not define the IPC/memory-manager boundary. IPC cannot own frame lifetimes or reverse page-table permissions, while a token boundary keeps those responsibilities in memory management. Counting logical bytes preserves the specified backpressure contract independently of storage representation; fixed slots avoid implicit kernel allocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 686, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
