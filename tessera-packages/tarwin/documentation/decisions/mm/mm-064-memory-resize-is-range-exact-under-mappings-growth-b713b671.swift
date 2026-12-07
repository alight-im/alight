import DocKit

/// DocKit conversion of `MM-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-064 — Memory.resize is range-exact under mappings.", path: "tarwin/decisions/mm/mm-064-memory-resize-is-range-exact-under-mappings-growth-b713b671")
enum DecisionMM064MemoryResizeIsRangeExactUnderB713B671 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Memory.resize` is range-exact under mappings. Growth may always proceed without checking mappings. Shrinkage is Busy exactly when the removed byte range intersects an existing mapping; unmapped tails may still be removed. Cache-policy changes remain Busy while any mapping exists because they are object-wide metadata changes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §6.3 makes shrinking Busy only when it intersects a mapping; an object-wide resize veto rejected valid growth and tail trimming. Cache-policy mutation is object-wide, so its existing any-mapping Busy gate remains the coherent rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 728, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
