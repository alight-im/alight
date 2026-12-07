import DocKit

/// DocKit conversion of `LD-108` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-108 — Signed native-image validation exposes signingInspectionScratchCount, the signed…", path: "tarwin/decisions/ld/ld-108-signed-native-image-validation-exposes-21cf7f52")
enum DecisionLD108SignedNativeImageValidationExposes21CF7F52 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Signed native-image validation exposes `signingInspectionScratchCount`, the signed counterpart of the unsigned workspace query. Its count is structural and pre-cryptographic: the 54-chaining-value BLAKE3 tree floor or, rounded to whole chaining values, the larger of eight bytes per dispatch set when TLD1 v2 fields need fallback storage and eight bytes per decoded relative/authenticated/TLS relocation destination. Those two validation phases reuse the same workspace rather than summing their requirements.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §§7.2 and 8.2 require complete loader validation in fixed caller-owned kernel storage but do not define how a caller sizes it. Without a signed-image query every caller either guessed a constant too small for bitmap-dense RELR or dispatch-field images or duplicated the loader's private record decoding. Making the requirement explicit keeps admission allocation-free while preserving exact sufficiency across both signing states.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1460, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
