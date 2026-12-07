import DocKit

/// DocKit conversion of `MM-131` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-131 — Memory-object spaces use a caller-owned allocator index for empty object records and ordinary free frames.", path: "tarwin/decisions/mm/mm-131-memory-object-spaces-use-a-caller-owned-allocator-a68d8376")
enum DecisionMM131MemoryObjectSpacesUseACallerA68D8376 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Memory-object spaces use a caller-owned allocator index for empty object records and ordinary free frames. The index is built once during space initialization; create/destroy and frame allocation/release thread intrusive links through currently unused records or slots, so those operations do not scan unrelated objects or resident memory. Contiguous reserve runs remain range metadata because contiguity, not merely membership, is their allocation constraint.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.2 forbids implicit kernel allocation and Tarwin's performance rule forbids allocator operations whose cost grows with unrelated objects or populated memory. Caller-owned fixed index storage preserves the no-heap boundary while intrusive free lists make ordinary object and frame lifecycle work independent of scale; contiguous allocation still must examine candidate runs because a scattered free list cannot prove physical adjacency.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1062, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
