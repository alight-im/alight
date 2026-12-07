import DocKit

/// DocKit conversion of `LD-086` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-086 — Validate that CFI instruction streams decode: every CIE initial-instruction stream and…", path: "tarwin/decisions/ld/ld-086-validate-that-cfi-instruction-streams-decode-every-cie-7db6f919")
enum DecisionLD086ValidateThatCfiInstructionStreamsDecode7DB6F919 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate that CFI instruction streams decode: every CIE initial-instruction stream and every FDE instruction stream must consist of whole DWARF call-frame operations inside its record extent — primary advance/offset/restore forms, the defined extended operations (including operandless `DW_CFA_AARCH64_negate_ra_state` at 0x2d), length-delimited expression blocks treated as opaque, and no unknown opcodes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.6.3 requires CFI exact at every instruction; a stream that does not decode as whole operations cannot be exact anywhere, so the image is not unwindable and must be rejected rather than reinterpreted.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1089, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
