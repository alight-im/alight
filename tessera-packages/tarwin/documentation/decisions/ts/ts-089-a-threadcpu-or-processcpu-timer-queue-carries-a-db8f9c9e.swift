import DocKit

/// DocKit conversion of `TS-089` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-089 — A ThreadCpu or ProcessCpu timer queue carries a fixed nonzero thread or process KOID…", path: "tarwin/decisions/ts/ts-089-a-threadcpu-or-processcpu-timer-queue-carries-a-db8f9c9e")
enum DecisionTS089AThreadcpuOrProcesscpuTimerQueueDB8F9C9E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A ThreadCpu or ProcessCpu timer queue carries a fixed nonzero thread or process KOID binding in its constructor, while Monotonic, Boot and UTC queues carry the system binding. Mismatched, zero or object-bound system-clock combinations fail construction.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TS-053 requires each CPU-time timer queue to be bound to exactly one measured clock identity, but scalar nanosecond deadlines alone cannot distinguish one thread or process clock from another. Making the binding part of construction turns a wrong-clock queue into unrepresentable state while leaving deadline arithmetic and fixed heap behavior unchanged.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1603, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
