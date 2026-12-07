import DocKit

/// DocKit conversion of `DV-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-007 — Scoring rule 3's 'driver of the device's vendor' is decided structurally: a candidate…", path: "tarwin/decisions/dv/dv-007-scoring-rule-3-s-driver-of-the-device-ae8225e6")
enum DecisionDV007ScoringRule3SDriverOfAE8225E6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Scoring rule 3's 'driver of the device's vendor' is decided structurally: a candidate whose match dictionary constrains the device vendor property (`pci.vendor`, `usb.vendor` or `hid.vendor`) outranks one whose dictionary does not, within the same specificity and score.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §6.2 does not define how the manager knows a driver is 'of the device's vendor'; driver packages carry no vendor identity separate from their match dictionaries, so the dictionary's own vendor constraint is the only evidence available at match time.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1073, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
