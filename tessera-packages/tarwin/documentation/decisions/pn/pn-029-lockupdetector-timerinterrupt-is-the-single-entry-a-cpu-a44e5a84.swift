import DocKit

/// DocKit conversion of `PN-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-029 — LockupDetector.timerInterrupt is the single entry a CPU's timer interrupt calls: it…", path: "tarwin/decisions/pn/pn-029-lockupdetector-timerinterrupt-is-the-single-entry-a-cpu-a44e5a84")
enum DecisionPN029LockupdetectorTimerinterruptIsTheSingleEntryA44E5A84 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `LockupDetector.timerInterrupt` is the single entry a CPU's timer interrupt calls: it stamps the interrupt heartbeat, runs the soft check on the CPU itself, then the hard check on its neighbour, and returns the first unhealthy verdict.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The order matters (a check made before the stamp would measure the CPU's own tick period against its neighbour's observer) and belongs in one place rather than in each architecture's interrupt path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2793, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
