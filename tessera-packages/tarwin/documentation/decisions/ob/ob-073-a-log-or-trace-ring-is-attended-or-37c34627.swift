import DocKit

/// DocKit conversion of `OB-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-073 — A log or trace ring is attended or unattended.", path: "tarwin/decisions/ob/ob-073-a-log-or-trace-ring-is-attended-or-37c34627")
enum DecisionOB073ALogOrTraceRingIs37C34627 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A log or trace ring is attended or unattended. Rings start attended, as before: a full ring loses the new record and counts it. `KernelLog.setUnattended(_:cpu:)` and `KernelTraceRings.setUnattended(_:)` say that no service reads the ring; then the kernel takes the oldest record itself when the ring is full (it advances the tail word by the one slot the new record needs), so the ring always holds the newest records and nothing is counted lost. The flag changes only under the log's writer word or the CPU ring's busy flag. A service that starts reading begins at the ring's tail word (`KernelLogRingView.tail()`, `KernelTraceRingView.tail()`). `panicRecordTails` finds the log and trace tail sections of a committed panic record for whoever collects it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.4 puts "the tail" of the kernel log and trace in the panic record. Before the logger and trace services run, after one dies, and in any image without them, a ring that refuses new records when full would hold the oldest history, which ends long before the panic. Taking the oldest record on the kernel's side keeps the single-writer ring and its wire layout unchanged and keeps the rule that a service never loses a record it has not read: the mode is used only while there is no such service.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 463, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
