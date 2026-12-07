import DocKit

/// DocKit conversion of `MM-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-070 — Copy-on-write clones and slices of contiguous memory are ordinary clone objects, never contiguous objects.", path: "tarwin/decisions/mm/mm-070-copy-on-write-clones-and-slices-of-contiguous-9f4940a2")
enum DecisionMM070CopyOnWriteClonesAndSlices9F4940A2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Copy-on-write clones and slices of contiguous memory are ordinary clone objects, never contiguous objects. While a contiguous parent writes a clone-shared frame, the parent keeps its reserve frame and the snapshot is copied once into ordinary memory for every clone entry sharing that frame; writes through a clone use the ordinary copy-on-write direction. A clone has physical base zero even when its initial backing is shared contiguous memory.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.3 does not exempt contiguous objects from clone or slice operations, but normal copy-on-write would move the parent entry to ordinary memory and destroy its contiguous layout. Reverse copying is the only direction that preserves both the snapshot and every externally meaningful parent frame. The clone itself cannot claim contiguity because later writes copy individual pages into ordinary memory.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 790, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
