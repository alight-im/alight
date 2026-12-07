import DocKit

/// DocKit conversion of `TS-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-022 — Preemption tracing measures the outermost continuously disabled interval on each CPU.", path: "tarwin/decisions/ts/ts-022-preemption-tracing-measures-the-outermost-continuously-d2598bca")
enum DecisionTS022PreemptionTracingMeasuresTheOutermostContinuouslyD2598BCA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Preemption tracing measures the outermost continuously disabled interval on each CPU. Nested spinlock and per-CPU sections do not restart the measurement; a backwards monotonic sample permanently fails that CPU's monitor closed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.9 bounds preemption-off time but does not define nested measurement. Measuring only inner lock scopes would let nested sections evade the bound; losing track after a clock failure cannot prove safety.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 664, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
