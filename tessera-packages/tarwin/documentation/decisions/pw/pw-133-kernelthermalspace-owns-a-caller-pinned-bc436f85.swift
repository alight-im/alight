import DocKit

/// DocKit conversion of `PW-133` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-133 — KernelThermalSpace owns a caller-pinned ThermalPropagationTable and every evaluation is…", path: "tarwin/decisions/pw/pw-133-kernelthermalspace-owns-a-caller-pinned-bc436f85")
enum DecisionPW133KernelthermalspaceOwnsACallerPinnedBC436F85 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelThermalSpace` owns a caller-pinned `ThermalPropagationTable` and every evaluation is propagated as one machine-wide round instead of through the former whole-machine `powerApplyThermalState` hook. The composition implements three narrower machine requirements: `powerThermalProgramFrequency` finds and serializes one cluster governor and invokes the table-supplied `ThermalClusterPressure.program` without installing class enforcement; `powerThermalFrequencyKept` answers positive evidence only after the frequency ceiling is in force; and `powerThermalEnforce` installs the propagated scheduler class caps and placement answer. Cluster registration and hot-plug removal go through the thermal space so they share the evaluation serialization, later asynchronous evidence enters through the space's `refreshFrequencyEvidence` rather than a side door, and the round is retained for audit as `propagationRound` and in `KernelThermalPollOutcome`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PW-132 made frequency-before-class propagation exact inside `TarwinThermal`, but PW-122 still let a kernel composition refresh each governor independently. On a multi-cluster machine that can install class restriction on one cluster while another remains uncapped, the inverse of section 26.4's ordered protection. The machine still owns where governors, actuators and scheduler coordinators live and how they serialize with dispatch; putting the table in the thermal space makes the ordering part of the kernel boundary rather than folklore every composition must repeat. Positive evidence remains a machine answer because only the composition knows whether an accepted write is synchronous proof or an asynchronous request. Removing the old hook rather than keeping it as a fallback prevents a new composition from accidentally bypassing the two-phase round. Keeping `powerApplyThermalState` beside the propagation hooks was rejected because a composition could choose the old unordered path and the kernel boundary would carry two meanings. Having the thermal space scan for governors itself was rejected because their ownership and dispatch serialization are composition-specific. Treating actuator acceptance as enforcement evidence universally was rejected because coordinated or asynchronous frequency hardware may accept a request before any CPU is actually capped.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 245, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
