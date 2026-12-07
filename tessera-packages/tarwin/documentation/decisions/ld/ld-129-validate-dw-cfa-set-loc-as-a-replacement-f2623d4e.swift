import DocKit

/// DocKit conversion of `LD-129` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-129 — Validate DW_CFA_set_loc as a replacement row location: decode its operand under the…", path: "tarwin/decisions/ld/ld-129-validate-dw-cfa-set-loc-as-a-replacement-f2623d4e")
enum DecisionLD129ValidateDwCfaSetLocAsF2623D4E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate `DW_CFA_set_loc` as a replacement row location: decode its operand under the linked CIE's pointer encoding including the encoding's alignment rule, and when that encoding has an absolute or pc-relative non-indirect application base, require the target to lie inside the FDE's function extent before applying later advance operations from the replacement location. Other application bases remain structural-only, as in LD-078 and LD-085.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.6.3 requires CFI exact at every instruction of the function. `DW_CFA_set_loc` is not an advance, so treating it as opaque bytes would both misalign aligned encodings and leave a row location able to escape the function; rejecting only the forms whose base the format fixes avoids inventing meaning for implementation-defined bases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1094, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
