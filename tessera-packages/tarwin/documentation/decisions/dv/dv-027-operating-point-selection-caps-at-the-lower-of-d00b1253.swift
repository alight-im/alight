import DocKit

/// DocKit conversion of `DV-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-027 — Operating-point selection caps at the lower of the power service's policy ceiling and…", path: "tarwin/decisions/dv/dv-027-operating-point-selection-caps-at-the-lower-of-d00b1253")
enum DecisionDV027OperatingPointSelectionCapsAtTheD00B1253 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Operating-point selection caps at the lower of the power service's policy ceiling and Tarwin's thermal cap, picks the highest published point at or below that ceiling, and falls back to the device's lowest published point when even that exceeds the ceiling. Operating-point levels are device-local ordering values only; a publication with duplicate levels is ambiguous and yields no selection.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §16.5 says drivers select operating points "under the power service's policy and Tarwin's thermal caps" without defining how the two constraints compose or what happens at the bottom of the scale. Taking the minimum is the only reading that honors both authorities, since neither can relax the other; the lowest-point fallback is forced because hardware cannot operate below its own slowest operating point, while duplicate levels would make "highest admissible" undefined.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1135, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
