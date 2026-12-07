import DocKit

/// DocKit conversion of `LD-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-079 — Validate the LSDA pointer in augmented FDEs: when the linked CIE carries the L…", path: "tarwin/decisions/ld/ld-079-validate-the-lsda-pointer-in-augmented-fdes-when-e02ec14d")
enum DecisionLD079ValidateTheLsdaPointerInAugmentedE02EC14D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate the LSDA pointer in augmented FDEs: when the linked CIE carries the `L` augmentation letter, the FDE augmentation data must open with a language-specific-data-area pointer decodable under the `L` encoding inside the data area, and with an absolute or pc-relative, non-indirect encoding the target must lie inside the `.tirlsda` section's image extent, which must then exist.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.4 gives every function with landing pads or a terminate code an LSDA in read-only data, and the FDE augmentation data is the only path from an unwound frame to that area. A pointer outside `.tirlsda` cannot name any function's data, so the frame's cleanup semantics would be unknowable.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1082, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
