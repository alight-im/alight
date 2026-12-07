import DocKit

/// DocKit conversion of `PD-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-002 — An input report is checked against its descriptor before delivery: an undeclared report…", path: "tarwin/decisions/pd/pd-002-an-input-report-is-checked-against-its-descriptor-79dc1bb5")
enum DecisionPD002AnInputReportIsCheckedAgainst79DC1BB5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An input report is checked against its descriptor before delivery: an undeclared report ID or a report shorter than declared is refused and not counted as a loss; bytes beyond the declared size are passed through unchanged. Values outside a field's logical range read as the HID null state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §13.2 requires reports to pass unchanged but does not say what happens to a report the descriptor does not describe. The input service must never index past a short report; padding to the packet size is common and harmless.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2152, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
