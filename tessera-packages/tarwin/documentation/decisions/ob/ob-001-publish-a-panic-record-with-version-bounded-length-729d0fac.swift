import DocKit

/// DocKit conversion of `OB-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-001 — Publish a panic record with version, bounded length, CRC32 and last-written commit byte.", path: "tarwin/decisions/ob/ob-001-publish-a-panic-record-with-version-bounded-length-729d0fac")
enum DecisionOB001PublishAPanicRecordWithVersion729D0FAC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Publish a panic record with version, bounded length, CRC32 and last-written commit byte. Clear it only after archival succeeds.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Warm reset may interrupt either write or collection. CRC detects damage; it does not authenticate provenance.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 391, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
