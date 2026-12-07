import DocKit

/// DocKit conversion of `MM-236` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-236 — Buddy contiguous allocations above one 64-page leaf are aligned runs of adjacent whole reserve leaves.", path: "tarwin/decisions/mm/mm-236-buddy-contiguous-allocations-above-one-64-page-leaf-6392632c")
enum DecisionMM236BuddyContiguousAllocationsAboveOne646392632C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Buddy contiguous allocations above one 64-page leaf are aligned runs of adjacent whole reserve leaves. A multi-leaf run is published only after every leaf is proven present, wholly free and physically adjacent through exact-address lookup, and each leaf carries the run's order in fixed metadata until the whole run is freed; a smaller-order free of part of the run is invalid. Ordinary leaves and fragmented reserve leaves are never candidates.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §14.4 requires contiguous allocations from boot-reserved regions but does not limit device allocations to the allocator's 64-page leaf. Composing larger power-of-two runs from whole leaves preserves the leaf bitmap representation and one-shot reserve ownership without implicit allocation or variable-size backing tables. Exact adjacency proofs keep ordinary per-CPU memory outside the reserve, while recording the run order prevents a physically contiguous DMA extent from being half-returned into independent use.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2907, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
