import DocKit

/// DocKit conversion of `PW-157` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-157 — KernelFrequencyComposition in power-kernel is the shared machine-facing implementation…", path: "tarwin/decisions/pw/pw-157-kernelfrequencycomposition-in-power-kernel-is-the-shared-aec478d5")
enum DecisionPW157KernelfrequencycompositionInPowerKernelIsTheAEC478D5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelFrequencyComposition` in `power-kernel` is the shared machine-facing implementation of the frequency half of `Power.setFrequencyCeiling` and thermal propagation. It is parameterized by the platform's pinned `ClusterFrequencyActuator` and a `KernelFrequencyClusterAccess` implementation. The access owns the only things the power package cannot know: where the scheduler keeps each `ClusterGovernor`, the dispatch serialization that governor already requires, and how class caps and thermal placement are installed. The composition owns the behavior that must be identical on every machine: `ClusterFrequencyActuator.controlPointFrequency(cluster:notAbove:)` binary-searches the certified points; a service ceiling is rounded down before the policy operation sees it; the lower governor maximum is rounded down again before the actuator request; a maximum no point satisfies refuses before any write; and frequency evidence is read under the same cluster serialization and is positive only when the actuator's latest request is exactly that rounded point, no coordinating CPU remains pending and the current request was not refused. Scheduler enforcement is deliberately forwarded through the same access so the frequency and enforcement phases share one cluster boundary. Measured against the real actuator with a register model, the policy operation stays level from 16 to 4,096 machine CPUs when only the same small cluster is driven.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The machine hook contracts already put governor lookup and scheduler serialization in the composition, but every host implementation was copying rounding, request and evidence logic independently. That duplication had exactly the wrong failure modes: a policy ceiling could be stored as an unrepresentable frequency, a thermal maximum could be rounded up or requested as a non-point, and an accepted first write could be mistaken for machine-wide enforcement while coordinated CPUs were still pending or had refused. Centralizing those decisions preserves the layering because the access remains the scheduler owner's boundary, while the power package owns the actuator contract it defined. Positive evidence is strict because §26.4 permits class enforcement to be relaxed only when the cheaper frequency step is actually in force.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 71, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
