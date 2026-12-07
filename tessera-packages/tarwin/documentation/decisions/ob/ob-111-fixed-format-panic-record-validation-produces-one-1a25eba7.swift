import DocKit

/// DocKit conversion of `OB-111` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-111 — Fixed-format panic-record validation produces one PanicRecordValidation: length, CPU…", path: "tarwin/decisions/ob/ob-111-fixed-format-panic-record-validation-produces-one-1a25eba7")
enum DecisionOB111FixedFormatPanicRecordValidationProduces1A25EBA7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Fixed-format panic-record validation produces one `PanicRecordValidation`: length, CPU count, cause and tail extents. `panicSize`, `panicRecordCause` and `panicRecordTails` are projections of that same validation, and the evidence reader consumes it directly rather than calling each convenience accessor in turn.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The accessors each used to prove the record independently, so the exact evidence reader paid three full checksum passes before it even validated tail contents and had to duplicate or rewalk structure to avoid them. One validation object keeps a single implementation of the canonical ordering and TLV rules while making the necessary cost plain: one fixed-format pass, one exact tail-evidence pass, and only then any delivery or export.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 234, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
