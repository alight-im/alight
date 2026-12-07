import DocKit

/// DocKit conversion of `LD-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-073 — Validate the .eh_frame_hdr binary-search table beyond its version: the three encoding…", path: "tarwin/decisions/ld/ld-073-validate-the-eh-frame-hdr-binary-search-table-6ea7775f")
enum DecisionLD073ValidateTheEhFrameHdrBinary6EA7775F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate the `.eh_frame_hdr` binary-search table beyond its version: the three encoding bytes use only defined DWARF exception-header encodings (legal low-nibble forms, no reserved 0x60/0x70 application bits), the `.eh_frame` pointer encoding is not omitted, the pointer and count values decode inside the section, every search-table entry decodes inside the section with no trailing bytes, and initial locations are non-decreasing under the entry encoding's signedness. An omitted count requires the section to end after the pointer. Pointer-target and FDE-index semantic validation remain separate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.6 requires `.eh_frame` indexed by a sorted binary-search table. Undefined encodings, truncated entries, trailing bytes or unsorted initial locations are not such a table; registering them would break the unwinder's binary search even when the section is otherwise well placed. Non-decreasing is the weakest reading of sorted; strictness is not stated.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1053, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
