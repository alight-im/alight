import DocKit

/// DocKit conversion of `LD-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-072 — Validate the decodable structure of every .eh_frame CIE after its version byte: the…", path: "tarwin/decisions/ld/ld-072-validate-the-decodable-structure-of-every-eh-frame-6fbcdf66")
enum DecisionLD072ValidateTheDecodableStructureOfEvery6FBCDF66 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate the decodable structure of every `.eh_frame` CIE after its version byte: the augmentation string is NUL-terminated inside the record, the code-alignment, data-alignment and return-register operands decode as bounded LEB128 within the record, and a `z`-led augmentation carries a decodable byte count whose data fits inside the record. Augmentation-letter semantics and remaining operand validation stay separate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.6 makes `.eh_frame` DWARF Call Frame Information. These operands are the fixed skeleton every CIE must decode before any augmentation meaning applies; a CIE that truncates them is not interpretable unwind information, and an unbounded augmentation length or overlong LEB must not drive unwinder arithmetic.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1052, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
