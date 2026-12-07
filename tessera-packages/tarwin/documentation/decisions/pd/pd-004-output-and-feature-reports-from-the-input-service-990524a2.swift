import DocKit

/// DocKit conversion of `PD-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-004 — Output and feature reports from the input service are sent only when their ID is…", path: "tarwin/decisions/pd/pd-004-output-and-feature-reports-from-the-input-service-990524a2")
enum DecisionPD004OutputAndFeatureReportsFromThe990524A2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Output and feature reports from the input service are sent only when their ID is declared and their length is exactly the declared size; GET_REPORT answers carrying another report's ID are hardware errors. SET_PROTOCOL(report) and SET_IDLE(0) are issued at bring-up and a stall of either is ignored.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec is silent on validating the service's bytes; a compromised client must not be able to send arbitrary control payloads through the driver. Both requests are optional for non-boot devices in HID 1.11 §7.2.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2154, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
