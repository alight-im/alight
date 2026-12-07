import DocKit

/// DocKit conversion of `NET-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-052 — IGMPv3/MLDv2 host membership of one interface and family is GroupMembershipTable, in…", path: "tarwin/decisions/net/net-052-igmpv3-mldv2-host-membership-of-one-interface-and-de58cf1b")
enum DecisionNET052Igmpv3Mldv2HostMembershipOfOneDE58CF1B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        IGMPv3/MLDv2 host membership of one interface and family is `GroupMembershipTable`, in words the owner supplies (`storageWords(capacity:sources:)`): group records found through an index keyed with a seed the owner draws, joined and departing groups each on a list in the order they were joined or left, and one timer a group (the sooner of its pending answer and the first of its owed repeats, at most 6 as the robustness variable is at most 7) in a `TimerHeap` beside one timer for the general answer, so `nextDeadline` is exact. A group left under a version 3 querier keeps its slot until its leave has been repeated; a join that finds no free slot takes the slot of the group left longest ago (its remaining repeats are dropped) and is refused (`.full`) only when every slot holds a joined group. The sources of pending group-and-source answers come from one pool shared by the table, at most 1024 a group and without duplicates; when the pool or the limit is exceeded the answer covers the whole group. `join`, `leave` and `timer` write each packet into the caller's buffer of `packetBytes(family)` bytes and hand it to `emit` before returning; a timer pass sends whole-group answers in the order they came due (a general answer in join order), then source answers and changes, then each older-version leave. `GroupMembership` in `LegacyArrayForms.swift` is the array form, growing by `move(into:)` when a join finds the table full.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.2 forbids allocation in kernel code, so the dictionaries, the lazily discarded heap entries (unbounded under repeated queries) and the per-group source arrays are replaced by storage sized once. One timer a group bounds the heap by the group count and makes the next deadline a read. RFC 3376 §5.2 and RFC 3810 §6.2 let a host answer for the whole group in place of a source list (the answer is a superset), so exhausting the source pool loses no report; RFC 3376 §5.1 makes leave retransmissions best-effort, so dropping the oldest departing group's repeats to admit a join keeps current listening correct.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        21.1, 8.2, 36
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1955, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
