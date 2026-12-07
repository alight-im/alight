import DocKit

/// DocKit conversion of `BO-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-016 — Tarwin's boot-time recovery key combination is Ctrl-R. tarboot polls already queued…", path: "tarwin/decisions/bo/bo-016-tarwin-s-boot-time-recovery-key-combination-is-8af18d2a")
enum DecisionBO016TarwinSBootTimeRecoveryKey8AF18D2A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Tarwin's boot-time recovery key combination is Ctrl-R. tarboot polls already queued UEFI console input without waiting, consuming at most eight strokes, treats Unicode control character 0x12 as that combination independent of the scan code, and never opens a shell or boot menu. Missing keyboard input is simply the absence of a recovery request.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.2 requires a key combination to select recovery but does not name one. UEFI simple input reports Ctrl-modified letters as control characters and does not expose reliable modifier state, while a blocking or unbounded keyboard wait would tax every normal boot. The eight-stroke bound covers the small firmware queues relevant at boot without letting malformed or continuously refilled input trap the loader in firmware.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 278, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
