import DocKit

/// DocKit conversion of `MM-122` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-122 — Small payloads whose alignment exceeds the 64 KiB small-zone limit are served by the…", path: "tarwin/decisions/mm/mm-122-small-payloads-whose-alignment-exceeds-the-64-kib-bd56a130")
enum DecisionMM122SmallPayloadsWhoseAlignmentExceedsTheBD56A130 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Small payloads whose alignment exceeds the 64 KiB small-zone limit are served by the individually guarded large-object allocator. The size threshold alone does not choose backing: `size > 64 KiB || alignment > 64 KiB` does. Ordinary small allocations with page-sized alignment remain in type slabs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The Swift kernel-profile `heap.alloc.raw` operation does not cap alignment at the small allocator's maximum size class. Rejecting a 32-byte allocation solely because it requested 128 KiB alignment made a valid kernel-profile allocation impossible; guarded individual mapping is the existing backing that can represent that alignment without inventing sparse slab placement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 855, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
