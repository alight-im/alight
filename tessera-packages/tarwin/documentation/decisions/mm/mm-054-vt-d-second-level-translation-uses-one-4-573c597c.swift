import DocKit

/// DocKit conversion of `MM-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-054 — VT-d second-level translation uses one 4 KiB four-level builder with device-only leaf…", path: "tarwin/decisions/mm/mm-054-vt-d-second-level-translation-uses-one-4-573c597c")
enum DecisionMM054VtDSecondLevelTranslationUses573C597C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        VT-d second-level translation uses one 4 KiB four-level builder with device-only leaf permissions (read bit 0, write bit 1, no user/execute/PAT), intermediate entries carrying both permissions, the aperture limit taken from firmware-reported address bits, and the translation arena unreachable by devices. Misaligned reads and writes are rejected by every translation leaf read-back, user and device alike.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        VT-d had firmware parsing but no table builder while arm/rv64 device translation is covered by the stage-2 formats; device-write-only leaves follow because a producing device never reads its output. The misaligned read-back hole surfaced in review of the VT-d audit test and the same reject applies retroactively to the user builders, since a misaligned lookup is never a translation query.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 645, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
