import DocKit

/// DocKit conversion of `TS-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-008 — Let a leap smear and an ordinary UTC slew share one 500 ppm credit schedule, with five…", path: "tarwin/decisions/ts/ts-008-let-a-leap-smear-and-an-ordinary-utc-0dea3d3a")
enum DecisionTS008LetALeapSmearAndAn0DEA3D3A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Let a leap smear and an ordinary UTC slew share one 500 ppm credit schedule, with five of every 216 credits assigned to the leap during its 24-hour window.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.1 specifies both rates but not their combination; sharing the budget can only slow corrections, never exceed the limit.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 545, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
