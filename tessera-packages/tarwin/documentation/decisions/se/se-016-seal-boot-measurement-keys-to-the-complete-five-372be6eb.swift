import DocKit

/// DocKit conversion of `SE-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-016 — Seal boot-measurement keys to the complete five-measurement boot state, not to one…", path: "tarwin/decisions/se/se-016-seal-boot-measurement-keys-to-the-complete-five-372be6eb")
enum DecisionSE016SealBootMeasurementKeysToThe372BE6EB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Seal boot-measurement keys to the complete five-measurement boot state, not to one selected PCR or an aggregate label. Unsealing requires equality of every independent §6.4 measurement.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.7 says keys are sealed to boot measurements without selecting a subset. Complete equality is the fail-closed boundary: a boot with different early-process or system software must not release a key merely because its boot-set measurement still matches.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 514, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
