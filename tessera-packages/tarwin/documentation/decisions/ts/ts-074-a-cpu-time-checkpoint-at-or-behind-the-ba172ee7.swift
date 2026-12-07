import DocKit

/// DocKit conversion of `TS-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-074 — A CPU-time checkpoint at or behind the measured ThreadCpu/ProcessCpu clock programs an…", path: "tarwin/decisions/ts/ts-074-a-cpu-time-checkpoint-at-or-behind-the-ba172ee7")
enum DecisionTS074ACpuTimeCheckpointAtOrBA172EE7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A CPU-time checkpoint at or behind the measured ThreadCpu/ProcessCpu clock programs an immediate architectural wake even when that clock currently has zero executing consumers. The zero-consumer suspension applies only to future checkpoints: a stopped clock cannot reach them until a scheduling transition starts a consumer and recomputes the conversion.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.2 does not define the boundary case in which the final accounting slice crosses a CPU-time timer exactly as its last consumer leaves execution. Treating an already-crossed checkpoint as due is the only behavior that preserves timer exactly-once delivery without depending on another thread of the same identity ever running again; future checkpoints still need no wake because the stopped clock cannot advance.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1435, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
