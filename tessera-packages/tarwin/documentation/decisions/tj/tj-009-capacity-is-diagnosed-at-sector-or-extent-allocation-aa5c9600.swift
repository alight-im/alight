import DocKit

/// DocKit conversion of `TJ-009` from the Tessera implementation decision log.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TJ-009 — Capacity is diagnosed at sector or extent allocation, not at beginTransaction", path: "tarwin/decisions/tj/tj-009-capacity-is-diagnosed-at-sector-or-extent-allocation-aa5c9600")
enum DecisionTJ009CapacityIsDiagnosedAtSectorOrAA5C9600 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Capacity is diagnosed at sector or extent allocation, not at `beginTransaction`
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS requires an error at capacity rather than destructive reuse, but a zero-append publication such as a fork allocates nothing and must keep the current high-water mark. Refusing to open transaction state would make a full volume unable even to publish that legal fork; refusing the first append or reservation enforces capacity exactly where storage would be consumed
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `docs/decisions.md`, line 16, in the Tessera implementation decision log.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
