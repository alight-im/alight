import DocKit

/// DocKit conversion of `MM-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-034 — Large-page promotion is decided end-to-end by composing mapping containment with object…", path: "tarwin/decisions/mm/mm-034-large-page-promotion-is-decided-end-to-end-4699c726")
enum DecisionMM034LargePagePromotionIsDecidedEnd4699C726 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Large-page promotion is decided end-to-end by composing mapping containment with object population: every base page in the extent must be resident or copy-on-write, while holes, compressed pages and swapped pages block promotion.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.2 requires transparent large pages only when the mapping is aligned and fully populated, and §13.5 makes the fault surroundings decide; physical contiguity belongs to the allocator, so the memory manager supplies exactly the population and containment half of the predicate.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 625, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
