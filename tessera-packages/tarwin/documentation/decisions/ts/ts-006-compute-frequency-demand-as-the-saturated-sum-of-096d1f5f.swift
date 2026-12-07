import DocKit

/// DocKit conversion of `TS-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-006 — Compute frequency demand as the saturated sum of decayed utilization and QoS boost…", path: "tarwin/decisions/ts/ts-006-compute-frequency-demand-as-the-saturated-sum-of-096d1f5f")
enum DecisionTS006ComputeFrequencyDemandAsTheSaturated096D1F5F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Compute frequency demand as the saturated sum of decayed utilization and QoS boost, raised to any active work-interval demand, then choose the least-energy point meeting it. Choose the lowest-power idle state whose residency fits the prediction and whose entry plus exit latency fits the QoS tolerance.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.7 names the inputs and objective but not their combination or tie ordering; saturating arithmetic and fail-closed latency checks avoid underprovisioning.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 524, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
