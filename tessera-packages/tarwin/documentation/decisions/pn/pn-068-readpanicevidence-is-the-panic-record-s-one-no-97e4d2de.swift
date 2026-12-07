import DocKit

/// DocKit conversion of `PN-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-068 — readPanicEvidence is the panic record's one no-allocation streaming reader.", path: "tarwin/decisions/pn/pn-068-readpanicevidence-is-the-panic-record-s-one-no-97e4d2de")
enum DecisionPN068ReadpanicevidenceIsThePanicRecordS97E4D2DE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `readPanicEvidence` is the panic record's one no-allocation streaming reader. It validates the committed record and every complete log and trace tail record before invoking a consumer callback, emits exactly one typed CPU value per CPU in CPU order, emits complete log entries and non-placeholder trace items in each tail's oldest-to-newest order, proves each trace item's CPU position from the tail's end, and reads architecture registers and backtrace PCs through the caller's immutable byte accessor rather than copying or assuming a register width.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §28.4 makes the preserved record boot-failure evidence, not merely a checksum-valid byte string. Every probe and test that walked TLVs by hand could diverge in placeholder handling, CPU order or malformed-tail treatment and still claim conformance. One streaming reader keeps the exact evidence interpretation beside the writer while remaining usable in the no-allocation kernel profile; validating before delivery prevents a diagnostic collector from archiving a partial interpretation as fact.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3117, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
