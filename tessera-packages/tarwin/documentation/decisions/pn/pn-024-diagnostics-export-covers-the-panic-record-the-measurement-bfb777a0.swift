import DocKit

/// DocKit conversion of `PN-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-024 — Diagnostics export covers the panic record, the measurement log, slot state and the…", path: "tarwin/decisions/pn/pn-024-diagnostics-export-covers-the-panic-record-the-measurement-bfb777a0")
enum DecisionPN024DiagnosticsExportCoversThePanicRecordBFB777A0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Diagnostics export covers the panic record, the measurement log, slot state and the recovery log on every image, and the kernel dump on debug images only. User data is never exported.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.3 with §28.4: recovery runs without the user's keys; only state readable without them is diagnostic.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2788, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
