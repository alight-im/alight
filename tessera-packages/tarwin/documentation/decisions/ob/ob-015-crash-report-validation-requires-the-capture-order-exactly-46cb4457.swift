import DocKit

/// DocKit conversion of `OB-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-015 — Crash-report validation requires the capture order exactly: fixed header, application…", path: "tarwin/decisions/ob/ob-015-crash-report-validation-requires-the-capture-order-exactly-46cb4457")
enum DecisionOB015CrashReportValidationRequiresTheCapture46CB4457 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Crash-report validation requires the capture order exactly: fixed header, application identifier, developer team, registers and frame section. The fixed header's identity lengths define the following TLV lengths; the frame payload must hold complete eight-byte PCs, stored-frame count and truncation bit must agree, and no trailing or reordered section is accepted even when its CRC is correct.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.4 requires crash reports but does not say whether the train-private container is a set of independently ordered TLVs or one canonical structure. Canonical ordering and cross-field validation make equality of valid reports byte-for-byte and prevent a corrupted or reassembled report with a valid checksum from being archived as a different but still parseable crash.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 405, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
