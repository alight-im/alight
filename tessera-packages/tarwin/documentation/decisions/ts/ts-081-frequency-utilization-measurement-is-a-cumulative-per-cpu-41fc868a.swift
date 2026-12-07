import DocKit

/// DocKit conversion of `TS-081` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-081 — Frequency-utilization measurement is a cumulative per-CPU counter of…", path: "tarwin/decisions/ts/ts-081-frequency-utilization-measurement-is-a-cumulative-per-cpu-41fc868a")
enum DecisionTS081FrequencyUtilizationMeasurementIsACumulative41FC868A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Frequency-utilization measurement is a cumulative per-CPU counter of scheduler-attributed thread execution, sampled at the same accounting barrier as dispatch. A frequency window is the difference of two samples from the same queue; idle contributes zero, migration and teardown leave execution on the CPU where it happened, and out-of-order or nonmonotonic samples are invalid rather than clamped. Cluster composition sums every member CPU's busy and elapsed windows in exact 128-bit arithmetic before one ppb division, with a zero-execution initialization sample supplying the first boot-to-now window and validation completing before caller snapshots are replaced. The counter is utilization input only: architectural interrupt and machine-switch overhead remains outside the portable scheduler boundary, while ThreadCpu/ProcessCpu keep their exact per-identity accounting.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.7 requires frequency selection from decayed utilization but does not define where busy time is measured or how a multi-CPU window is aggregated. Per-thread service totals retire with their slots and would make cluster history depend on resident-thread scans or teardown order; a cumulative queue counter is constant-time, survives those events and measures the same execution the scheduler attributes to runnable work. Wide summation avoids both UInt64 overflow at thousands of CPUs and precision loss from averaging separately rounded per-CPU ratios. Excluding architecture-owned overhead is the narrow portable boundary, and fail-closed sample ordering prevents a frequency governor from consuming a wrapped, partial or cross-CPU estimate.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1442, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
