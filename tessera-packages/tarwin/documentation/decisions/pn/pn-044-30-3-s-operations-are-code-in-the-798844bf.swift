import DocKit

/// DocKit conversion of `PN-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-044 — §30.3's operations are code in the nested package recovery/ (module…", path: "tarwin/decisions/pn/pn-044-30-3-s-operations-are-code-in-the-798844bf")
enum DecisionPN044303SOperationsAreCode798844BF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        §30.3's operations are code in the nested package `recovery/` (module `TarwinPanicRecovery`), which depends on `tarwin-update`, `tarwin-boot` and `trfs`. `RecoverySession` stays in `TarwinPanic` and keeps deciding; the module produces the evidence the session judges and performs what it admits. Device-specific parts are protocols the recovery boot set's composition implements: `EraseDevice` (secure element and user-data volume), `DiagnosticSource`, `DiagnosticSink`, and `SlotSystemInspector` for a system volume that is not plain TRFS media.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.3 says what recovery can do, not where the code lives. `TarwinPanic` depends only on `kcore` (PN-001) and is linked into every kernel; the update path and the file system are needed by the recovery kernel alone. Without the join, "repair" had rules and no mechanism, and nothing connected the session to the reinstallation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2808, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
