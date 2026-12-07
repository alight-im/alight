import DocKit

/// DocKit conversion of `LD-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-070 — Validate the version byte of every CIE record in .eh_frame: a CIE (identifier word…", path: "tarwin/decisions/ld/ld-070-validate-the-version-byte-of-every-cie-record-bdcf54db")
enum DecisionLD070ValidateTheVersionByteOfEveryBDCF54DB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate the version byte of every CIE record in `.eh_frame`: a CIE (identifier word zero) must carry at least a version byte, and that byte is 1, the only `.eh_frame` CIE version. Remaining CIE content validation and FDE validation stay separate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.6 makes `.eh_frame` DWARF Call Frame Information. The CIE version byte introduces the record's content interpretation, and `.eh_frame` admits exactly version 1; any other value is not a CIE the unwinder can read, so the image cannot carry the unwind information TVISA requires.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1050, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
