import DocKit

/// DocKit conversion of `AH-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-023 — The hosted machine models the predictor state section 25.8 protects…", path: "tarwin/decisions/ah/ah-023-the-hosted-machine-models-the-predictor-state-section-4291f4dd")
enum DecisionAH023TheHostedMachineModelsThePredictor4291F4DD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted machine models the predictor state section 25.8 protects (`Speculation.swift`): per CPU, a branch history that user code fills and an indirect-branch target it leaves (`runUserBranches`), with `userSteeredKernelBranchTarget` and `inheritedUserBranchTarget` reporting what a kernel branch or the next user code could be steered by. A machine's CPUs have a `HostedProcessorModel` (identifier, whether the predictor isolates privilege, whether it has a history-clearing instruction and a prediction barrier, history depth). `hostedSpeculationAdmission` resolves the entry mitigation from what the hardware reports first and `HostedSpeculationModelTable` second (a branch sequence of the row's length, zero for a model known not to be exposed); a CPU with no barrier, or exposed with no clearing instruction and no row, is unsupported and gets no control. `admitSpeculation` installs the result on the calling CPU; `takeException` applies it on entries from user mode only, before the handler runs. `crossProcessBoundary(fromJob:toJob:)` takes the barrier unless both identities are the same nonzero job. The guest and same-core rows of section 25.8 are AH-037.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.8 names the mitigations per boundary and a table of CPU models but a host process has no predictor the port can own, so without a model the hosted port could neither apply the mitigations nor let a host test see that they are applied where the section says. The resolution order and the fail-closed job rule are those of the hardware ports (AA-039, AX-041, SE-003): hardware enumeration needs no table row, the table is the only answer for a model that reports nothing, and an unknown job is never evidence of sharing one. A history depth in the model is what makes a row's sequence length matter: a sequence shorter than the history leaves user history behind.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2031, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
