import DocKit

/// DocKit conversion of `PW-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-046 — One transition at a time: PowerResourcePolicy admits a sleep only while running, runs…", path: "tarwin/decisions/pw/pw-046-one-transition-at-a-time-powerresourcepolicy-admits-a-fdfdc2aa")
enum DecisionPW046OneTransitionAtATimePowerresourcepolicyFDFDC2AA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        One transition at a time: `PowerResourcePolicy` admits a sleep only while running, runs `suspend` only for the token it admitted, and refuses a shutdown or restart while a sleep is admitted or recovering, and the reverse. A refused or rolled-back transition returns to running.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.1 and §9.4 name sleep, reboot and shutdown as operations of one resource and do not say what happens when two are asked for at once. `SystemSleep` and `SystemShutdown` each walk the same devices; interleaving them would suspend a device twice or resume one the other transition powered off.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1830, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
