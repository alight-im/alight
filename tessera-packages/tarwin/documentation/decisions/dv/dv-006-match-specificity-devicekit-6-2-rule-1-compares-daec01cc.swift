import DocKit

/// DocKit conversion of `DV-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-006 — Match specificity (DeviceKit §6.2 rule 1) compares the count of matched properties…", path: "tarwin/decisions/dv/dv-006-match-specificity-devicekit-6-2-rule-1-compares-daec01cc")
enum DecisionDV006MatchSpecificityDevicekit62RuleDAEC01CC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Match specificity (DeviceKit §6.2 rule 1) compares the count of matched properties first and uses the bus-identity-versus-class distinction as the tiebreak within the same count: a dictionary is a bus-identity match when it constrains vendor-and-device or vendor-and-product (PCI, USB or HID), otherwise a class match.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The rule lists both criteria in one sentence without a total order. Count-first matches the sentence's primary clause; identity as the tiebreak makes a vendor-and-device match always outrank a class match of equal arity, which is the only example the specification gives.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1072, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
