import DocKit

/// DocKit conversion of `TS-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-058 — ProcessCpu timer programming snapshots consumed CPU time and active consumer…", path: "tarwin/decisions/ts/ts-058-processcpu-timer-programming-snapshots-consumed-cpu-time-88f66d59")
enum DecisionTS058ProcesscpuTimerProgrammingSnapshotsConsumedCpu88F66D59 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ProcessCpu timer programming snapshots consumed CPU time and active consumer concurrency in one serialized lane scan. When that count is zero, the CPU-time checkpoint programs no architectural wake: the process clock cannot advance while no lane executes, and the scheduling transition that starts a consumer recomputes the conversion before the clock can move. Missing or inconsistent accounting evidence remains unavailable rather than dropped.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.2 does not define how execution-time timers interact with tickless idle programming. TS-053 and TS-056 already make consumed CPU time authoritative and require reconversion at scheduling transitions; treating a stopped process clock as no current wake is the narrow consequence, while an unavailable result for missing evidence prevents a timer from being silently lost.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1186, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
