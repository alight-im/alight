import DocKit

/// DocKit conversion of `MM-141` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-141 — Physical-memory inventory consumes the canonical ordered, disjoint TBIB memory-map…", path: "tarwin/decisions/mm/mm-141-physical-memory-inventory-consumes-the-canonical-ordered-6c29bf9c")
enum DecisionMM141PhysicalMemoryInventoryConsumesTheCanonical6C29BF9C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Physical-memory inventory consumes the canonical ordered, disjoint TBIB memory-map descriptors and composes them directly into aligned 64-page buddy leaves. Only whole pages inside explicit usable entries become one bits in a leaf's usable bitmap; ACPI-reclaimable entries join them only when the platform caller supplies explicit evidence that ACPI table use is finished. Inventory uses a linear counting pass before publication, so insufficient caller-owned arena storage publishes no partial leaf.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.1 supplies the memory map but does not specify how ownership reaches the §14.4 buddy allocator. The boot chain already validates ordering and disjointness; enforcing that contract fail-closed avoids inventing overlap priority between firmware claims. Bitmap insertion preserves partial leaf fragments without allocating unaligned edge pages, while the two-pass fixed-storage composition satisfies §8.2 and keeps boot inventory linear rather than proportional to unrelated memory.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1230, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
