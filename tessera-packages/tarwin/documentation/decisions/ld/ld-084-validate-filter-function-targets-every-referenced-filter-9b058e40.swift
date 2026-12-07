import DocKit

/// DocKit conversion of `LD-084` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-084 — Validate filter-function targets: every referenced filter-table entry's u32…", path: "tarwin/decisions/ld/ld-084-validate-filter-function-targets-every-referenced-filter-9b058e40")
enum DecisionLD084ValidateFilterFunctionTargetsEveryReferenced9B058E40 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate filter-function targets: every referenced filter-table entry's `u32` image-relative offset must lie inside an executable PT_LOAD memory extent of the image.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.4 defines filter entries as image-relative offsets of filter functions that the personality routine calls; an offset outside executable memory cannot name a function, so the filter semantics would be undefined.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1087, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
