import DocKit

/// DocKit conversion of `PN-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-019 — The watchdog is stopped for suspend and restarted on resume.", path: "tarwin/decisions/pn/pn-019-the-watchdog-is-stopped-for-suspend-and-restarted-a84389ee")
enum DecisionPN019TheWatchdogIsStoppedForSuspendA84389EE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The watchdog is stopped for suspend and restarted on resume. If the hardware cannot be stopped, suspend is refused.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A watchdog counting through suspend would reset a sleeping machine; one that cannot stop must keep being serviced.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2783, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
