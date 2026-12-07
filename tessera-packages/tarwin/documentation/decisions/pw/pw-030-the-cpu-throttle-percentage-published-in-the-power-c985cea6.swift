import DocKit

/// DocKit conversion of `PW-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-030 — The CPU throttle percentage published in the power page for a cluster is the share of…", path: "tarwin/decisions/pw/pw-030-the-cpu-throttle-percentage-published-in-the-power-c985cea6")
enum DecisionPW030TheCpuThrottlePercentagePublishedInC985CEA6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The CPU throttle percentage published in the power page for a cluster is the share of its nominal maximum frequency withheld by the thermal cap: 100 − floor(cap × 100 ÷ nominal), so any cap below nominal reports at least 1, and a cluster whose cap is not programmed reports 100.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §18 defines `cpuThrottlePercent` only as a percentage. Deriving it from the programmed cap makes the published value the enforced one; rounding toward more throttling never hides an active cap from applications that adapt their work to it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1814, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
