import DocKit

/// DocKit conversion of `TS-171` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-171 — Section 12.9 trace evidence is checked by fixed per-CPU storage in…", path: "tarwin/decisions/ts/ts-171-section-12-9-trace-evidence-is-checked-by-8148af61")
enum DecisionTS171Section129TraceEvidenceIs8148AF61 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 12.9 trace evidence is checked by fixed per-CPU storage in `PreemptionTraceChecker`: each completion costs constant time, the pass verdict is incremental, ordering is independent per processor, and a budget excess, backwards clock, overlapping same-CPU execution, out-of-order completion or CPU outside the declared machine is corrupt/failing evidence rather than dropped evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.9 requires continuous-integration tracing of preemption-off windows but does not define how a complete run is judged. Rescanning a trace would make validation cost grow with run length; accepting malformed ordering would let a broken tracer hide a violation. Per-CPU ordering is the strongest portable rule because windows on different CPUs may overlap while one processor cannot execute two windows at once. An empty trace is not itself a violation because coverage is a property of the run, while corrupt evidence always fails closed. Tests: `PreemptionTraceCheckerTests`; benchmark: `testRecordingCostIsIndependentOfTraceAndMachineSize`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3085, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
