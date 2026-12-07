import DocKit

/// DocKit conversion of `LD-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-071 — Validate that every FDE in .eh_frame links to a CIE: the nonzero identifier word is a…", path: "tarwin/decisions/ld/ld-071-validate-that-every-fde-in-eh-frame-links-1592f86d")
enum DecisionLD071ValidateThatEveryFdeInEh1592F86D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate that every FDE in `.eh_frame` links to a CIE: the nonzero identifier word is a backward distance from the identifier field itself to the start of an earlier CIE record in the same section, and that target must be the start of a validated CIE. FDE content validation remains separate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.6 makes `.eh_frame` DWARF Call Frame Information. An FDE has no meaning without its CIE, and the format links each FDE backward to one by exactly this offset; accepting a dangling or non-CIE link registers unwind records the unwinder cannot interpret.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1051, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
