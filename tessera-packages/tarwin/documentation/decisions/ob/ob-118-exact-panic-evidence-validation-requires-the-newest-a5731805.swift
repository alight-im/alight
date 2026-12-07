import DocKit

/// DocKit conversion of `OB-118` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-118 — Exact panic-evidence validation requires the newest complete log-tail record to be the…", path: "tarwin/decisions/ob/ob-118-exact-panic-evidence-validation-requires-the-newest-a5731805")
enum DecisionOB118ExactPanicEvidenceValidationRequiresTheA5731805 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Exact panic-evidence validation requires the newest complete log-tail record to be the panic composition's appended cause record: category `panic`, level `fault`, an untruncated 56-byte payload. The trace package proves that fixed shape but does not interpret the payload; the panic package owns the payload's canonical cause encoding.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PN-038 specifies that the record's log tail ends with the panic cause record, but OB-117's validator previously proved only that every complete tail record parsed. A checksum-valid record could therefore be archived as exact boot evidence while omitting the terminal cause or substituting another well-formed log record, weakening §28.4's evidence guarantee. The shape belongs to the panic-record format, while keeping payload interpretation out of the trace package preserves the package boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 160, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
