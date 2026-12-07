import DocKit

/// DocKit conversion of `OB-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-030 — Crash-record container version 2 stores the LibTessera fault reason as four…", path: "tarwin/decisions/ob/ob-030-crash-record-container-version-2-stores-the-libtessera-f851fef0")
enum DecisionOB030CrashRecordContainerVersion2StoresF851FEF0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Crash-record container version 2 stores the LibTessera fault reason as four little-endian bytes in the fixed header. The signing source, developer-mode and truncation flags move into the following three formerly reserved bytes, leaving process, thread, fault address and identity lengths unchanged. Version 1 records are not accepted as current evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera's CrashReport contract gives `reason` as a 32-bit value, while the first train-private container narrowed the snapshot interface and stored only two bytes. Although the currently listed Swift runtime trap numbers are small, exception identity is part of crash evidence and must not lose high bits or implementation-defined reason space before the report reaches the crash service. Reusing the existing reserved bytes keeps the fixed header and all later offsets stable; bumping the train-private container version prevents a two-byte interpretation from being mistaken for the wider field.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 420, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
