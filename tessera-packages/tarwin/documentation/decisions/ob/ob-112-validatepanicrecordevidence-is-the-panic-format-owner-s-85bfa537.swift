import DocKit

/// DocKit conversion of `OB-112` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-112 — validatePanicRecordEvidence is the panic format owner's validation-only proof of exact…", path: "tarwin/decisions/ob/ob-112-validatepanicrecordevidence-is-the-panic-format-owner-s-85bfa537")
enum DecisionOB112ValidatepanicrecordevidenceIsThePanicFormatOwner85BFA537 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `validatePanicRecordEvidence` is the panic format owner's validation-only proof of exact boot-failure evidence: fixed capture structure plus every complete log and trace tail record. `validatePanicTailEvidence` is the shared tail half, `collectPanic` and recovery's `BootDiagnosticSource` require the whole proof before archiving, exporting or clearing RAM, and `readPanicEvidence` consumes the same proof rather than a private copy of tail validation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PN-068 made the evidence interpretation canonical, but it lived in the panic-record bridge while `collectPanic` still archived any fixed-format record with a correct checksum. A malformed tail inside such a record could therefore be copied out and erased as if it were exact evidence. Keeping the validation beside the tail format makes every collector and typed reader agree; validation remains bounded and linear in the record.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 227, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
