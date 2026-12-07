import DocKit

/// DocKit conversion of `TS-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-023 — A work interval boosts its members to UserInteractive when estimated remaining work no…", path: "tarwin/decisions/ts/ts-023-a-work-interval-boosts-its-members-to-userinteractive-a41a1097")
enum DecisionTS023AWorkIntervalBoostsItsMembersA41A1097 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A work interval boosts its members to UserInteractive when estimated remaining work no longer fits the remaining window, and keeps that boost until completion if the deadline passes. The boost has independent run-queue state rather than sharing the wait-donation field.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.4 requires a boost when an interval is about to miss but does not name its target class or interaction with QoS donation. UserInteractive is the highest non-realtime class; independent state prevents interval completion from accidentally revoking IPC or mutex donation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 665, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
