import DocKit

/// DocKit conversion of `OB-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-053 — TarwinCounterCalls binds the PerformanceSession start, read and stop calls to the…", path: "tarwin/decisions/ob/ob-053-tarwincountercalls-binds-the-performancesession-start-read-babe8b07")
enum DecisionOB053TarwincountercallsBindsThePerformancesessionStartReadBABE8B07 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinCounterCalls` binds the `PerformanceSession` start, read and stop calls to the counters of the CPU the caller runs on (`performanceSessionCall`) and object destruction to a stop (`performanceSessionDestroyed`). A session's target is the KOID of its thread or process, the number the scheduler gives `CpuCounters.switched`; a system session's target is not used. A start names its selection; a session started again counts under a new selection and adds to the same total. A read answers the events counted since the session was first started.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3 names the object and OB-050 to OB-052 the counters; the object's operations take the hardware as closures so that it depends on no counter code. The binding lives with the counters so the object package stays free of them and a system-call provider has one function to call per session call.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 443, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
