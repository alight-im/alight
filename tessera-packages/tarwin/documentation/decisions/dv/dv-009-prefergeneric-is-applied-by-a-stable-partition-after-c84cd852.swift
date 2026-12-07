import DocKit

/// DocKit conversion of `DV-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-009 — preferGeneric is applied by a stable partition after ordinary ranking and exclusions…", path: "tarwin/decisions/dv/dv-009-prefergeneric-is-applied-by-a-stable-partition-after-c84cd852")
enum DecisionDV009PrefergenericIsAppliedByAStableC84CD852 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `preferGeneric` is applied by a stable partition after ordinary ranking and exclusions: candidates whose dictionaries do not constrain the device vendor keep their relative order before vendor-constraining candidates. It does not weaken specificity or declared score within either group and never admits a non-matching driver.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §6.5 names the override but not how it interacts with the total order of §6.2. A stable partition is the narrowest interpretation: it reverses only the vendor-origin advantage, rather than discarding the rest of the ranking evidence or matching requirements.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1075, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
