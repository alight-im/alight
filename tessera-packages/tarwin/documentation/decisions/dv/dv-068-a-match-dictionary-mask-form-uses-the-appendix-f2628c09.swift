import DocKit

/// DocKit conversion of `DV-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-068 — A match dictionary mask form uses the Appendix A.2 fields exactly as named: mask is the…", path: "tarwin/decisions/dv/dv-068-a-match-dictionary-mask-form-uses-the-appendix-f2628c09")
enum DecisionDV068AMatchDictionaryMaskFormUsesF2628C09 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A match dictionary mask form uses the Appendix A.2 fields exactly as named: `mask` is the bit-selection mask and `bits` is the exact expected value of `property & mask`. The mask must be nonzero, and expected bits outside the mask reject the dictionary at validation rather than creating a form that can never match.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The table's JSON shape was easy to read as a value/mask pair because the first placeholder is named `value`, but its prose says the masked bits equal `bits`. Treating `mask` as the selector is the only reading consistent with both the field name and prose. Rejecting impossible expected bits follows the same fail-closed validation as malformed ranges, empty arrays and empty prefixes; silently keeping an impossible predicate would hide a packaging error as a driver that never probes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1176, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
