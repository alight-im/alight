import DocKit

/// DocKit conversion of `PN-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-018 — The watchdog timeout must exceed the hard-lockup interval and hold at least two service intervals.", path: "tarwin/decisions/pn/pn-018-the-watchdog-timeout-must-exceed-the-hard-lockup-61da3a95")
enum DecisionPN018TheWatchdogTimeoutMustExceedThe61DA3A95 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The watchdog timeout must exceed the hard-lockup interval and hold at least two service intervals. The train's policy is a 30 s timeout serviced every 5 s. Hardware that cannot count the timeout is refused.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The lockup detectors must fire first so that a lockup leaves a panic record; the hardware reset is the backstop that leaves none. Two intervals tolerate one delayed service.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2782, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
