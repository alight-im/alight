import DocKit

/// DocKit conversion of `TS-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-013 — Wake-CPU and operating-point selection first obey ISA, isolation and class core rules.", path: "tarwin/decisions/ts/ts-013-wake-cpu-and-operating-point-selection-first-obey-1b2b7d77")
enum DecisionTS013WakeCpuAndOperatingPointSelection1B2B7D77 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Wake-CPU and operating-point selection first obey ISA, isolation and class core rules. Among legal CPUs, meeting demand outranks energy and efficiency-core preference; when none meet it, greatest capacity is the fallback before the ordinary energy/load ordering.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.6 requires demand-aware lowest-energy placement but does not rank demand against the Utility efficiency preference or define the no-capable-CPU case. This ordering never violates hard placement rules and avoids leaving a runnable thread without a CPU.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 655, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
