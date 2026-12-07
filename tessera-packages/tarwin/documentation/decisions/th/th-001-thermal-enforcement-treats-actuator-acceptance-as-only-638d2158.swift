import DocKit

/// DocKit conversion of `TH-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TH-001 — Thermal enforcement treats actuator acceptance as only half of the frequency step: a…", path: "tarwin/decisions/th/th-001-thermal-enforcement-treats-actuator-acceptance-as-only-638d2158")
enum DecisionTH001ThermalEnforcementTreatsActuatorAcceptanceAs638D2158 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Thermal enforcement treats actuator acceptance as only half of the frequency step: a composition must also supply positive evidence that the selected or last accepted operating point is at or below the ceiling. When either evidence is absent, the scheduler receives the next step of §26.4 rule 1's order (Fair to Serious, Serious to Critical; Nominal has no further step) while the process-visible band remains the measured band. Energy-aware placement has thermal headroom only for a complete Nominal evaluation whose ceiling is enforced.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 26.4 orders frequency capping before work-class restriction but does not say what happens when the frequency hardware cannot keep the cap. Inventing success would leave the machine above a hardware thermal limit with no compensating step; making the escalation internal rather than a second visible thermal state preserves rule 2's four-state contract and does not tell processes the machine is hotter than its sensors say. Limiting headroom to enforced Nominal keeps Utility placement from filling a processor whose first thermal response is already needed or whose cap is uncertain.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3043, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
