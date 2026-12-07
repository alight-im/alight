import DocKit

/// DocKit conversion of `TH-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TH-005 — Frequency-enforcement evidence is a refreshable input to the enforcement decision, not…", path: "tarwin/decisions/th/th-005-frequency-enforcement-evidence-is-a-refreshable-input-to-152f0acf")
enum DecisionTH005FrequencyEnforcementEvidenceIsARefreshable152F0ACF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Frequency-enforcement evidence is a refreshable input to the enforcement decision, not a one-time property of the thermal evaluation. When positive evidence that a committed ceiling is kept arrives after the propagation round, the cluster recomputes from the stored application and lifts exactly the escalation; when that evidence is lost it escalates again. The process-visible measured band never changes on this path, unchanged decisions publish nothing, and the direct cluster slot keeps the refresh constant-time.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 26.4 does not say how frequency hardware whose accepted operating point becomes effective later composes with the protection order. Treating the initial absence of evidence conservatively (TH-001) without a refresh path would leave Background, Utility and UserInitiated restricted after the frequency cap had in fact become effective, while treating acceptance as immediate enforcement would leave a window above the hardware limit. Refreshing only enforcement evidence preserves rule 2: sensors, not actuator bookkeeping, decide the four states processes see. Tests: `ThermalPropagationTests` frequency-evidence refresh cases; benchmark: `testFrequencyEvidenceRefreshCostDoesNotGrowWithClusterCapacity`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3048, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
