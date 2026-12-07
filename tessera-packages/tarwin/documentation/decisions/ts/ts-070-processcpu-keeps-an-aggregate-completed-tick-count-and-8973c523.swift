import DocKit

/// DocKit conversion of `TS-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-070 — ProcessCpu keeps an aggregate completed tick count and links active per-CPU lanes…", path: "tarwin/decisions/ts/ts-070-processcpu-keeps-an-aggregate-completed-tick-count-and-8973c523")
enum DecisionTS070ProcesscpuKeepsAnAggregateCompletedTick8973C523 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ProcessCpu keeps an aggregate completed tick count and links active per-CPU lanes intrusively in their caller-owned lane records. Run begin/end maintains the index in constant time, while a process snapshot touches exactly that process's live lanes rather than every CPU lane in the machine.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.1 requires exact ProcessCpu accounting and section 12.5 makes the accounting subject change at synchronous-IPC donation boundaries, but does not specify the accounting index. Those boundaries are scheduler-hot operations; scanning the section-32 CPU ceiling for every snapshot would make its cost depend on unrelated hardware rather than the process's actual concurrency. The links use space already pinned for lanes, preserving section 8.2's no-implicit-allocation rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1431, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
