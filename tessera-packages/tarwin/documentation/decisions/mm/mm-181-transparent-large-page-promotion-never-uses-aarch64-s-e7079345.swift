import DocKit

/// DocKit conversion of `MM-181` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-181 — Transparent large-page promotion never uses aarch64's 64 GiB block kind; that form is…", path: "tarwin/decisions/mm/mm-181-transparent-large-page-promotion-never-uses-aarch64-s-e7079345")
enum DecisionMM181TransparentLargePagePromotionNeverUsesE7079345 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Transparent large-page promotion never uses aarch64's 64 GiB block kind; that form is direct-map-only evidence, while anonymous and file-cache promotion is limited to the 2 MiB contiguous form and 32 MiB block form.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.2 qualifies the 64 GiB aarch64 block as “for the direct map”. Treating it as an ordinary transparent candidate would let a sufficiently aligned user or file-cache mapping occupy a translation shape the architecture reserves for kernel physical-memory coverage, conflating two different ownership and split/merge domains.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1671, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
