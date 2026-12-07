import DocKit

/// DocKit conversion of `PW-152` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-152 — PowerCallMachine.powerThermalEvaluationApplied is the exact kernel-composition…", path: "tarwin/decisions/pw/pw-152-powercallmachine-powerthermalevaluationapplied-is-the-08b4aa76")
enum DecisionPW152PowercallmachinePowerthermalevaluationappliedIsThe08B4AA76 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PowerCallMachine.powerThermalEvaluationApplied` is the exact kernel-composition observation point for an applied thermal evaluation. `KernelThermalSpace.evaluateAndApply` and `pollFirmwareAndApply` call it once with the evaluation and Boot instant after the evaluation is the state in force, machine-wide frequency and scheduler enforcement have completed, and the PowerInfo revision and pressure publication have been installed, while the thermal lock is still held. In a firmware poll the call precedes the next-deadline announcement and lock release. The default implementation observes nothing; `TarwinPowerKernelLog`'s `PowerThermalObservation.reportEvaluation` is the composition's deduplicating §28.1 consumer of the hook. The hook is bounded and non-sleeping and never reenters the thermal space or changes enforcement.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PW-069 made changes of the thermal state in force kernel-log events, but the production thermal space gave a composition no moment at which that state, its enforcement and its publications were all true. Logging after `evaluateAndApply` returned is outside the thermal lock and can reorder between concurrent polls or describe a state already superseded; logging before propagation or publication can claim a transition whose protection or process-visible state never happened. One serialized hook makes observability follow the same atomic transition as enforcement while keeping tarwin-power independent of the log package.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Logging inside `KernelThermalSpace` directly (rejected: power-kernel would depend upward on tarwin-trace). Deriving transitions from `Power.thermalState` reads (rejected: readers can miss a state or duplicate a repeated read, and cost grows with polling rather than transitions). Calling the hook before enforcement to lower latency (rejected: a log entry could precede protection that the machine then refuses to install). Omitting the hook because tests can inspect the returned evaluation (rejected: production compositions need the serialized boundary, not a host test's return value).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 107, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
