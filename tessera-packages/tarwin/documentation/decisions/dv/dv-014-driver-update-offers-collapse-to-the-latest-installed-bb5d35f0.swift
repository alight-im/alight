import DocKit

/// DocKit conversion of `DV-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-014 — Driver update offers collapse to the latest installed version: a newer installation…", path: "tarwin/decisions/dv/dv-014-driver-update-offers-collapse-to-the-latest-installed-bb5d35f0")
enum DecisionDV014DriverUpdateOffersCollapseToTheBB5D35F0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Driver update offers collapse to the latest installed version: a newer installation supersedes an older still-pending update for the same node rather than queueing behind it, and time spent inside one replacement is not idle time available to a newer offer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §8.8 requires replacement at the node's next idle point but does not define multiple updates arriving before that point. Replacing once directly to the newest installed driver minimizes downtime and prevents an obsolete intermediate version from becoming live only because it arrived first.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1122, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
