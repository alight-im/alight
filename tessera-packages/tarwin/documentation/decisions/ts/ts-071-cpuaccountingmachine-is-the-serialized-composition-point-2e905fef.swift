import DocKit

/// DocKit conversion of `TS-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-071 — CPUAccountingMachine is the serialized composition point between architecture switch…", path: "tarwin/decisions/ts/ts-071-cpuaccountingmachine-is-the-serialized-composition-point-2e905fef")
enum DecisionTS071CpuaccountingmachineIsTheSerializedCompositionPoint2E905FEF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `CPUAccountingMachine` is the serialized composition point between architecture switch frames and process/thread CPU clocks. It closes the outgoing accounting subject in the scheduler end hook before frame save, opens the incoming subject in the begin hook after frame restore, uses `charging` rather than `executing` as the subject, and latches any unmatched or rejected run as an accounting failure instead of dropping or fabricating time.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 12.5 and 17.1 require exact CPU-time accounting at synchronous-IPC donation and context-switch boundaries but do not name the object that pairs a portable scheduler with an architecture machine and the CPU-time owner. Making the pairing explicit keeps the architecture free of process-accounting policy, keeps KOID resolution in the clock owner, and preserves the exact ordering the hooks define. A latched failure is fail-closed because continuing after a rejected counter sample or mismatched subject would make ThreadCpu/ProcessCpu partially ordered rather than exact.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1432, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
