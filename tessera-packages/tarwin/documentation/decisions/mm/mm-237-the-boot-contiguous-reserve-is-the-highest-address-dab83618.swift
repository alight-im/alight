import DocKit

/// DocKit conversion of `MM-237` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-237 — The boot contiguous reserve is the highest-address suffix of buddy leaves: one leaf in…", path: "tarwin/decisions/mm/mm-237-the-boot-contiguous-reserve-is-the-highest-address-dab83618")
enum DecisionMM237TheBootContiguousReserveIsTheDAB83618 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The boot contiguous reserve is the highest-address suffix of buddy leaves: one leaf in sixteen of the machine, rounded down but never below one when at least two leaves exist. A one-leaf machine reserves nothing because surrendering its only leaf would leave ordinary allocation empty; contiguous allocation there simply fails as resource exhaustion. The suffix keeps the reserved class physically contiguous wherever the memory map itself is contiguous, while holes remain harmless because multi-leaf allocation proves exact adjacency.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §14.4 requires reserved regions sized at boot but gives no size or placement. A small proportional share scales with memory without a platform-specific table, and the highest-address suffix avoids interleaving reserve ownership through the ordinary per-CPU shares. Using whole leaves preserves one-shot immutable class assignment; exact adjacency validation in MM-236 means fragmented firmware maps degrade to smaller contiguous allocations rather than falsely joining disjoint memory.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2908, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
