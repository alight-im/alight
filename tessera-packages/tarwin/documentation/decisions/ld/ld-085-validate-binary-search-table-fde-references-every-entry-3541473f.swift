import DocKit

/// DocKit conversion of `LD-085` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-085 — Validate binary-search-table FDE references: every entry's second value, decoded under…", path: "tarwin/decisions/ld/ld-085-validate-binary-search-table-fde-references-every-entry-3541473f")
enum DecisionLD085ValidateBinarySearchTableFdeReferences3541473F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate binary-search-table FDE references: every entry's second value, decoded under the table encoding with an absolute or pc-relative, non-indirect application, must land exactly on an FDE record start in `.eh_frame`. Other application bases pass structural validation only.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.6.1 makes `.eh_frame_hdr` an index of the frame section: an entry pointing anywhere but an FDE start cannot name an unwind entry, so binary search would hand the unwinder meaningless bytes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1088, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
