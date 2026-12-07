import DocKit

/// DocKit conversion of `BO-143` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-143 — The developer-mode measurement's position is adjacency evidence, not merely later…", path: "tarwin/decisions/bo/bo-143-the-developer-mode-measurement-s-position-is-adjacency-e96aaf10")
enum DecisionBO143TheDeveloperModeMeasurementSPositionE96AAF10 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The developer-mode measurement's position is adjacency evidence, not merely later ordering. `verifyMeasuredBootLog`, `eventLogDeveloperMode` and `replayColdFirmwarePCRs` refuse a correctly formed PCR 9 developer-mode statement unless the immediately preceding event is the boot-configuration measurement. The refusal evidence is unchanged (`developerModeMeasurementMalformed` in composition verification and nil in the firmware-log readers), no machine state or ordering phase changes, and a boot whose statement is already directly behind the configuration verifies exactly as before.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        BO-077 and §25.5 place the single developer-mode statement directly behind the boot-configuration measurement. Before this proof a substituted or corrupted log could move the statement later in the event stream while still replaying consistently: every reader accepted any position after the configuration, so live-PCR equality could make the corrupted ordering look machine-authenticated even though the statement was no longer in its required position. Tests: `MeasuredBootVerificationTests.aSeparatedDeveloperStatementIsExactEvidence` and the firmware replay adjacency refusals.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 65, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
