import DocKit

/// DocKit conversion of `PW-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-070 — The thermal poll logs the state in force only when it or the completeness of its input…", path: "tarwin/decisions/pw/pw-070-the-thermal-poll-logs-the-state-in-force-eaf332df")
enum DecisionPW070TheThermalPollLogsTheStateEAF332DF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The thermal poll logs the state in force only when it or the completeness of its input changes (`ThermalLogState`), and always for the first evaluation after boot. The state in force for an incomplete evaluation is Critical, as `ClusterGovernor` applies it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A poll runs many times a second for the life of the machine; one entry per poll would fill the log ring and push out every other category. A change is what a reader needs, and stale input clearing while the zone stays Critical is a change.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1854, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
