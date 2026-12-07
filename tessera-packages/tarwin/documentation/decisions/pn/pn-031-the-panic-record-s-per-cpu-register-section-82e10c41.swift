import DocKit

/// DocKit conversion of `PN-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-031 — The panic record's per-CPU register section is the capture area's stop status byte…", path: "tarwin/decisions/pn/pn-031-the-panic-record-s-per-cpu-register-section-82e10c41")
enum DecisionPN031ThePanicRecordSPerCpu82E10C41 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The panic record's per-CPU register section is the capture area's stop status byte followed by the saved registers, and its log tail ends with the encoded cause (PN-002) as a log record of its own (PN-038). The section 35 code handed to the record writer is parsed from `PanicCode`'s spelling.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The record keeps one code (§28.4); the status byte tells a reader which CPUs answered, and how, without a second format. Going through the spelling keeps one definition of the codes on each side with no shared numbering.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2795, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
