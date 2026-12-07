import DocKit

/// DocKit conversion of `MM-192` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-192 — The user regions follow Appendix A.2 as corrected by TW-030: userRegion classes 2^32 to…", path: "tarwin/decisions/mm/mm-192-the-user-regions-follow-appendix-a-2-as-5cdb5b80")
enum DecisionMM192TheUserRegionsFollowAppendixA5CDB5B80 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The user regions follow Appendix A.2 as corrected by TW-030: `userRegion` classes `2^32` to `2^43` as the image region and `2^43` to `2^46` as ordinary mappings (`imageRegionBase`, `ordinaryMappingRegionBase`, `ordinaryMappingRegionEnd` in `Mapping.swift`), so `ImageReservations` accepts every position the loader's 28-bit draw can produce.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The package still ended the image region at `2^40`, the value TW-030 replaced, so a reservation the loader drew at or above `2^40` was refused.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1701, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
