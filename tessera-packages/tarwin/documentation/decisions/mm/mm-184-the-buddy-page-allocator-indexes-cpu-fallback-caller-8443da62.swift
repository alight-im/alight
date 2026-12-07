import DocKit

/// DocKit conversion of `MM-184` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-184 — The buddy page allocator indexes CPU fallback: caller-owned storage holds one bit per…", path: "tarwin/decisions/mm/mm-184-the-buddy-page-allocator-indexes-cpu-fallback-caller-8443da62")
enum DecisionMM184TheBuddyPageAllocatorIndexesCpu8443DA62 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The buddy page allocator indexes CPU fallback: caller-owned storage holds one bit per CPU for each of the 14 (use, order) list classes, set exactly while that CPU's list head is nonempty, under one summary word per class naming the nonzero bitmap words. A CPU whose own list cannot serve an order takes the next indexed CPU after it, cyclically, in two bit scans; an exhausted class refuses after consulting only the caller's list. Every list-head write goes through one function that updates the bitmap and summary with it. The per-CPU allocator caches accept the same 4,096-CPU limit as the buddy set.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.4 requires per-CPU page lists and per-CPU caches, and §32 sets 4,096 CPUs. Walking every CPU's list head on fallback made an allocation on an exhausted or lopsided machine cost up to 4,095 head probes, and the cache fronts refused more than 64 CPUs outright. Sixty-four words per class is the exact bitmap for the §32 limit, so one summary word suffices and no deeper hierarchy is needed. Starting after the requester rather than at CPU 0 keeps fallback from draining the lowest-numbered CPUs first; the spec does not define a fallback order.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1693, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
