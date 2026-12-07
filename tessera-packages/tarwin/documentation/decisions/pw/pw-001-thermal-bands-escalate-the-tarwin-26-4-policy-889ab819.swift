import DocKit

/// DocKit conversion of `PW-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-001 — Thermal bands escalate the Tarwin §26.4 policy as: Fair applies only the lower cluster…", path: "tarwin/decisions/pw/pw-001-thermal-bands-escalate-the-tarwin-26-4-policy-889ab819")
enum DecisionPW001ThermalBandsEscalateTheTarwin26889AB819 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Thermal bands escalate the Tarwin §26.4 policy as: Fair applies only the lower cluster frequency ceiling, Serious additionally restricts Background and Utility CPU time, and Critical additionally caps UserInitiated. UserInteractive and Deadline receive no scheduler quota at any band, though the hardware frequency ceiling applies to them. Default is not one of the classes §26.4 orders the power composer to cap.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec names the escalation order but not which thermal state begins each step. This mapping uses the four published states monotonically, applies cheaper frequency control before scheduler exclusion, and reserves the most disruptive cap for Critical while protecting interactive and real-time work as required.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1095, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
