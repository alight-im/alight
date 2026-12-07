import DocKit

/// DocKit conversion of `BO-121` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-121 — EarlyBootComposition.establishMemoryInventory now preserves the machine's usable…", path: "tarwin/decisions/bo/bo-121-earlybootcomposition-establishmemoryinventory-now-6f3441f3")
enum DecisionBO121EarlybootcompositionEstablishmemoryinventoryNow6F3441F3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `EarlyBootComposition.establishMemoryInventory` now preserves the machine's usable physical memory as composition evidence rather than reducing the immutable map to only a byte total. The caller pins worst-case fixed scratch with capacity for one region per memory-map descriptor; that is the exact maximum knowable before reading mutable map bytes, and avoiding a validation pass followed by a second copy pass prevents the artifact from depending on two different readings. Scratch too small for that worst case, unrepresentable or misaligned scratch memory, overlap with the immutable boot-information block and overlap with the map bytes are exact pre-write refusal evidence. On success the artifact carries every kind-0 descriptor's exact base, length, kind and attributes in immutable memory-map order, `usableMemoryRegionCount` and `usableMemoryRegion(at:)` copy that evidence out without exposing the scratch lifetime, and the total remains checked arithmetic over the same regions. Heap establishment therefore consumes sizing evidence whose backing extents still exist for the memory composition instead of a total whose frames cannot be named.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 14.4 makes the machine's memory inventory the authority the memory composition is established over, but does not state how much of the immutable map must survive as named evidence. A byte total whose frames cannot be named would let heap establishment consume a number detached from the extents it claims, and a validation pass followed by a second copy pass would let the artifact depend on two different readings of mutable map bytes. Worst-case caller-pinned scratch of one region per descriptor keeps the artifact fixed-capacity, single-read and exact before the first write. Tests: `EarlyBootCompositionTests.memoryInventoryPreservesExactUsableExtentsAsBootEvidence`, `twoUsableRegions`, `anInventoryWithoutUsableMemoryCannotEstablishAnything`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 188, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
