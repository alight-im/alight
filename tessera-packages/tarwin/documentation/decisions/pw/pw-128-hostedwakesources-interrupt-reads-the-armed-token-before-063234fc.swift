import DocKit

/// DocKit conversion of `PW-128` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-128 — HostedWakeSources.interrupt reads the armed token before anything else: an interrupt of…", path: "tarwin/decisions/pw/pw-128-hostedwakesources-interrupt-reads-the-armed-token-before-063234fc")
enum DecisionPW128HostedwakesourcesInterruptReadsTheArmedToken063234FC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HostedWakeSources.interrupt` reads the armed token before anything else: an interrupt of the running machine — all but a sliver of its life — costs one atomic load and is never scanned against the wake lines. Line matching happens only while a suspend is armed, when an interrupt is the rare event the machine waits for. The token already read is handed to the gate signal, which validates it against the cycle the gate holds, so a disarm landing between the load and the signal is safe.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The machine's interrupt handler offers every interrupt to the wake sources. Matching first and checking the token afterwards made every interrupt of the running machine pay a scan linear in the board's wake-line count — exactly the growth the workspace performance rule forbids, for a wake decision that cannot apply while nothing is armed. The hosted benchmark measures one interrupt at 8 and at 512 wake lines and holds the cost level.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3093, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
