import DocKit

/// DocKit conversion of `PW-131` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-131 — The composition-facing kernel log join is the nested package tarwin-power/kernel-log…", path: "tarwin/decisions/pw/pw-131-the-composition-facing-kernel-log-join-is-the-52433a40")
enum DecisionPW131TheCompositionFacingKernelLogJoin52433A40 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The composition-facing kernel log join is the nested package `tarwin-power/kernel-log` (product `TarwinPowerKernelLog`), and the service-visible `PowerSleepTransition` and `PowerFrequencyCeilingApplication` outcomes move from `TarwinPowerKernel` to `TarwinPower` because they are power semantics rather than call-kernel implementation. `TarwinPowerKernel` keeps source-compatible aliases. `PowerTransitionObservation` owns the composition's `SystemPowerStateMachine` at the exact `powerSleepAdmitted`, `powerSleepFinished`, standby-exit and `powerShutdownAccepted` machine-requirement points: each accepted transition is written to the kernel log and the same event is returned for the power trace ring, with sleep follow-ups preserved. `PowerThermalObservation` owns the thermal poll's `ThermalLogState`, and `KernelLog` extensions report service-call outcomes that have no transition hook: refused sleep admission, degraded recovery, unaccepted shutdown results and effective frequency-ceiling programming.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PW-069 and PW-070 defined the log sites, but no production source imported `TarwinPowerLog`: every kernel composition would otherwise reimplement the same state-machine and event mapping, and PW-071 assigns that join to the composition layer rather than to lower power packages. Putting the outcome semantics in `TarwinPower` lets the join compile without the call-context, IPC and completion-port stack that implements the machine hooks. Keeping the transition event as the return value prevents the log and trace ring from diverging, while call outcomes that never reach a transition hook are logged where their result is known.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3111, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
