import DocKit

/// DocKit conversion of `PR-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-034 — At a filter site an unarmed point passes.", path: "tarwin/decisions/pr/pr-034-at-a-filter-site-an-unarmed-point-passes-6abc1acf")
enum DecisionPR034AtAFilterSiteAnUnarmed6ABC1ACF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        At a filter site an unarmed point passes. An armed point whose hit fails (wrong context, budget overrun, malformed or disallowed verdict, redirect to something that is not an endpoint, or no verdict) drops the packet or refuses the delivery. Every failed hit increments a per-point failure counter; the point does not detach itself.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A filter that fails open would let a broken probe disable the policy it implements. Detach needs the attachment owner's pins, which a hit does not hold, so the hit reports and the owner (with the counter as evidence) decides.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 367, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
