import DocKit

/// DocKit conversion of `LD-077` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-077 — Validate FDE augmentation-data structure: when the linked CIE augmentation string…", path: "tarwin/decisions/ld/ld-077-validate-fde-augmentation-data-structure-when-the-linked-e3f284a9")
enum DecisionLD077ValidateFdeAugmentationDataStructureWhenE3F284A9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate FDE augmentation-data structure: when the linked CIE augmentation string begins with `z`, the FDE content after `initial_location` and `address_range` must open with a ULEB128 byte count whose data lies wholly inside the FDE record extent. FDEs of unaugmented CIEs carry no augmentation data.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DWARF CFI gives augmented FDEs a length-delimited data area so consumers can skip what they do not interpret; a count that overruns the record makes the boundary between augmentation data and CFI instructions unknowable, so the image cannot be unwound safely.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1080, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
