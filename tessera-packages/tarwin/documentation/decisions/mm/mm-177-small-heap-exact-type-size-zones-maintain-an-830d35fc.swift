import DocKit

/// DocKit conversion of `MM-177` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-177 — Small-heap exact type/size zones maintain an intrusive doubly linked availability chain…", path: "tarwin/decisions/mm/mm-177-small-heap-exact-type-size-zones-maintain-an-830d35fc")
enum DecisionMM177SmallHeapExactTypeSizeZones830D35FC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Small-heap exact type/size zones maintain an intrusive doubly linked availability chain containing only slabs with nonzero ready slots. Provision links a new slab, consuming the last ready slot unlinks it, and MTE free or quarantine completion relinks a previously full slab. Allocation and cache refill start at the exact zone's availability head after AVL key lookup rather than walking full same-key slab history.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.2 makes zones insert-only for type isolation, while Tarwin's performance rule forbids allocation cost from growing with the number of historical slabs. Availability membership is dynamic state separate from permanent zone membership: the slab's virtual range and type key never change, but full slabs no longer enter every allocation scan. Doubly linked fixed metadata keeps link and unlink constant-time without implicit allocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1552, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
