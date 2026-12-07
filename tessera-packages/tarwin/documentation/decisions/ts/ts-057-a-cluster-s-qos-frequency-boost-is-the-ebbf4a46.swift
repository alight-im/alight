import DocKit

/// DocKit conversion of `TS-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-057 — A cluster's QoS frequency boost is the maximum platform-supplied boost among scheduling…", path: "tarwin/decisions/ts/ts-057-a-cluster-s-qos-frequency-boost-is-the-ebbf4a46")
enum DecisionTS057AClusterSQosFrequencyBoostEBBF4A46 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A cluster's QoS frequency boost is the maximum platform-supplied boost among scheduling contexts actually running on that cluster's CPUs, not a sum and not a resident-thread maximum. Ready, sleeping and suspended threads contribute zero until dispatched; donated synchronous IPC contributes the donor context's effective class because that is the context being scheduled and charged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.7 requires scaling frequency by the QoS boost of running threads but does not define numeric boosts or their aggregation. Concurrency is already measured in decayed utilization, so summing equal class boosts would overprovision merely parallel work; the maximum is the smallest urgent-class floor consistent with the requirement. Counting only running contexts avoids raising frequency for work that has not won dispatch, while donation must not lose the caller's urgency.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1185, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
