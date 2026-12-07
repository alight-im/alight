import DocKit

/// DocKit conversion of `LD-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-020 — Validate the target note's complete feature closure exactly against TVISA 26.11.1…", path: "tarwin/decisions/ld/ld-020-validate-the-target-note-s-complete-feature-closure-1d648d6e")
enum DecisionLD020ValidateTheTargetNoteSComplete1D648D6E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate the target note's complete feature closure exactly against TVISA 26.11.1 section 30.2 before CPU-feature admission. Architecture modifiers contribute only their listed features; duplicate, unknown or cross-architecture modifiers reject. A nonempty tuning suffix is non-semantic text because tuning never changes the feature set.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IMAGE-WIRE requires the note to carry the complete implied closure. Earlier structural admission trusted that closure for nonbaseline targets, allowing an image to understate the CPU requirements it declared. TVISA-TUNING.md is not owned normative material here, so tuning model names are not recognized.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 543, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
