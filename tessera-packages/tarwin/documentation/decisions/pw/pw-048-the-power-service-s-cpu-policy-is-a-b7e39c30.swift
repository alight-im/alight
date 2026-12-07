import DocKit

/// DocKit conversion of `PW-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-048 — The power service's CPU policy is a per-cluster frequency ceiling on ClusterGovernor…", path: "tarwin/decisions/pw/pw-048-the-power-service-s-cpu-policy-is-a-b7e39c30")
enum DecisionPW048ThePowerServiceSCpuPolicyB7E39C30 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The power service's CPU policy is a per-cluster frequency ceiling on `ClusterGovernor` (`setPolicyCeiling`, zero for none). The programmed maximum is the lower of the ceiling and the thermal band's limit, it is programmed at once without waiting for a temperature sample, and an actuator that refuses it denies dispatch exactly as for a band change.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §9.4 lists "CPU … power policy" among what the Power resource grants and §26.3 leaves DVFS selection to the scheduler under limits. A ceiling composes with §26.4 by construction: policy can only lower what thermal allows, never raise it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1832, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
