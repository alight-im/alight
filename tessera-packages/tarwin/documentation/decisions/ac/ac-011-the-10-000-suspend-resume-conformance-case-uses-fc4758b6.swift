import DocKit

/// DocKit conversion of `AC-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-011 — The 10,000 suspend/resume conformance case uses a strict tarwin-power-cycles v1 prefix…", path: "tarwin/decisions/ac/ac-011-the-10-000-suspend-resume-conformance-case-uses-fc4758b6")
enum DecisionAC011The10000SuspendResumeConformanceFC4758B6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The 10,000 suspend/resume conformance case uses a strict `tarwin-power-cycles` v1 prefix bound to the fresh collection UUID, exact architecture and build. It records decimal successful-cycle and failed-cycle counts before raw output; a pass requires at least 10,000 successful cycles and zero failures. Malformed or stale structure is not verified, while an explicit shortfall or failure fails even when the result row says pass.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 names 10,000 cycles per reference device but no lab encoding. Without machine-readable counters a one-line pass claim could hide a short run, and binding the collection prevents replaying an earlier run's count as current evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 490, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
