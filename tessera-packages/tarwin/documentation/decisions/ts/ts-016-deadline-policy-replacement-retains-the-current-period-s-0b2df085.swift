import DocKit

/// DocKit conversion of `TS-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-016 — Deadline policy replacement retains the current period's consumed deadline service…", path: "tarwin/decisions/ts/ts-016-deadline-policy-replacement-retains-the-current-period-s-0b2df085")
enum DecisionTS016DeadlinePolicyReplacementRetainsTheCurrent0B2DF085 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Deadline policy replacement retains the current period's consumed deadline service, including across temporary QoS demotion. A different period is refused until the reservation is revoked and its last period has expired.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.3 limits each thread to its budget per period but does not define live policy replacement. Retaining the debit prevents policy changes from replenishing budget early; refusing a different period avoids rephasing around that debit until a safe transition is available.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 658, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
