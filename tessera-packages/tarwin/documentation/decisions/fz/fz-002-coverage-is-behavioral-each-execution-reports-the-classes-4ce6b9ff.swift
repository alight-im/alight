import DocKit

/// DocKit conversion of `FZ-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-002 — Coverage is behavioral: each execution reports the classes it reached (verdict, refusal…", path: "tarwin/decisions/fz/fz-002-coverage-is-behavioral-each-execution-reports-the-classes-4ce6b9ff")
enum DecisionFZ002CoverageIsBehavioralEachExecutionReports4CE6B9FF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Coverage is behavioral: each execution reports the classes it reached (verdict, refusal reason, structural shape) and an input joins the corpus only when it reaches a class no earlier input reached. Compiler edge instrumentation is not used.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The harness must run unchanged on the hosted build and on the three kernel targets, where sanitizer coverage runtimes are unavailable; class coverage also bounds the corpus by the vocabulary, so a continuous run's memory and per-execution cost do not grow with its length.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2301, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
