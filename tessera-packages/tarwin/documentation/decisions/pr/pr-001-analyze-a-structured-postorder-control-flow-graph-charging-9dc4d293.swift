import DocKit

/// DocKit conversion of `PR-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-001 — Analyze a structured postorder control-flow graph, charging the larger branch and full proven loop count.", path: "tarwin/decisions/pr/pr-001-analyze-a-structured-postorder-control-flow-graph-charging-9dc4d293")
enum DecisionPR001AnalyzeAStructuredPostorderControlFlow9DC4D293 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Analyze a structured postorder control-flow graph, charging the larger branch and full proven loop count. Reject unknown nodes, effects or bounds.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        No profile escape through unexamined paths. A signed object also needs an immutable pin and matching hook/maps.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 332, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
