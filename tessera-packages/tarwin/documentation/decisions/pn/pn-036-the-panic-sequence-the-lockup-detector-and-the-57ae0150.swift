import DocKit

/// DocKit conversion of `PN-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-036 — The panic sequence, the lockup detector and the watchdog servicer are exercised against…", path: "tarwin/decisions/pn/pn-036-the-panic-sequence-the-lockup-detector-and-the-57ae0150")
enum DecisionPN036ThePanicSequenceTheLockupDetector57AE0150 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The panic sequence, the lockup detector and the watchdog servicer are exercised against the hosted machine, the section 28.4 record writer and the section 6.5 slot selector from a package of its own, `tests/HostedPanic`, that depends on all four; `TarwinPanic` itself still depends only on `kcore`. The hosted watchdog is declared to be a `PlatformWatchdog` there.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §36.1 puts test dependencies outside the layering rule, but a test target in this package's manifest would make every build of `TarwinPanic` resolve the architecture port and the trace package. The conformance in the composition is where a kernel that links both states it; neither package names the other.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2800, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
