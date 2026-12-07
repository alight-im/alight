import DocKit

/// DocKit conversion of `PW-161` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-161 — ClusterFrequencyActuator has write-observing forms of requestFrequency and…", path: "tarwin/decisions/pw/pw-161-clusterfrequencyactuator-has-write-observing-forms-of-f55907ed")
enum DecisionPW161ClusterfrequencyactuatorHasWriteObservingFormsOfF55907ED {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ClusterFrequencyActuator` has write-observing forms of `requestFrequency` and `applyPending`, and `KernelFrequencyComposition` threads that boundary through policy ceilings, thermal programming and `applyPendingFrequency`. The observer is a non-optional, non-escaping closure so a capturing kernel hook does not allocate closure storage in a no-allocation frequency path. It runs once for each accepted hardware write after the actuator records it: a synchronous request reports the calling CPU only when that CPU belongs to the cluster and its port accepts; a scheduler pass reports every accepted catch-up write on its own CPU; publication without a write, an already-current register and a refusal report nothing. `EnergyAccountingMachine.frequencyChanged` is the intended bounded hook.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 26.5 accounts CPU energy by run time per frequency, so the accounting boundary is the moment a CPU's performance request reaches hardware. Request publication is not that moment for coordinated clusters, and a port refusal is positive evidence of the opposite. Inferring the boundary from a final pass outcome is also wrong because one pass can cross more than one request. Reporting only accepted writes keeps every machine from reimplementing coordination and refusal cases incorrectly while keeping the energy machine scheduler-owned. Tests: `FrequencyCompositionTests` write-observation ordering, refusal and energy-hook cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 29, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
