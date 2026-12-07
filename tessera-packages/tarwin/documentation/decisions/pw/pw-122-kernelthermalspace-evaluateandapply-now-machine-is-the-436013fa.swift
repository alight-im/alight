import DocKit

/// DocKit conversion of `PW-122` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-122 — KernelThermalSpace.evaluateAndApply(now:machine:) is the kernel thermal poll's enforcement step.", path: "tarwin/decisions/pw/pw-122-kernelthermalspace-evaluateandapply-now-machine-is-the-436013fa")
enum DecisionPW122KernelthermalspaceEvaluateandapplyNowMachineIsThe436013FA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelThermalSpace.evaluateAndApply(now:machine:)` is the kernel thermal poll's enforcement step. It stores the evaluation as the state in force and, before releasing the thermal lock, calls the machine requirement `powerApplyThermalState`; that requirement refreshes every cluster governor with the same evaluation under the composition's dispatch serialization. Actuator programming in that requirement is bounded and non-sleeping, and a refusal is the governor's existing fail-closed zero maximum rather than a separate thermal error.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.4 rule 1 says the kernel's thermal policy first caps cluster frequencies, but the space previously only stored an evaluation and no interface carried it to the governors. The machine owns where governors live and how they serialize with dispatch, exactly as for `Power.setFrequencyCeiling`, while the thermal space owns making one evaluation atomic with the stored answer. Holding the thermal lock across application prevents a sample or removal from reordering between observation and enforcement; the lock order is thermal outside cluster serialization, matching power-policy outside cluster serialization. Incomplete input already evaluates Critical and an actuator failure already denies new dispatch slices, so no new error channel is needed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2880, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
