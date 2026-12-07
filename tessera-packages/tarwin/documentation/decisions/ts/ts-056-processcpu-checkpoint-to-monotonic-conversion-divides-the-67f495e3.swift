import DocKit

/// DocKit conversion of `TS-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-056 — ProcessCpu checkpoint-to-Monotonic conversion divides the remaining consumed-CPU…", path: "tarwin/decisions/ts/ts-056-processcpu-checkpoint-to-monotonic-conversion-divides-the-67f495e3")
enum DecisionTS056ProcesscpuCheckpointToMonotonicConversionDivides67F495E3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ProcessCpu checkpoint-to-Monotonic conversion divides the remaining consumed-CPU nanoseconds by the number of threads in that process currently executing, rounding up to the first representable instant; ThreadCpu uses one consumer. The owner recomputes at every scheduling transition, so preemption can only delay the actual accounting delivery. This refines TS-053's continuous-execution conversion for parallel processes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TS-053 did not account for several threads of one process consuming ProcessCpu simultaneously. Treating the aggregate clock as advancing one nanosecond per real nanosecond programs the architectural deadline after the process has already crossed it; dividing by the current concurrency is the earliest instant consistent with the measured clock while delivery still retests consumed CPU time.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1184, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
