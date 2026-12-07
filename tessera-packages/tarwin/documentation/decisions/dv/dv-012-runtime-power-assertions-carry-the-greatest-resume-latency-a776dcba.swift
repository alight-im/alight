import DocKit

/// DocKit conversion of `DV-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-012 — Runtime power assertions carry the greatest resume latency their client tolerates in whole milliseconds.", path: "tarwin/decisions/dv/dv-012-runtime-power-assertions-carry-the-greatest-resume-latency-a776dcba")
enum DecisionDV012RuntimePowerAssertionsCarryTheGreatestA776DCBA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Runtime power assertions carry the greatest resume latency their client tolerates in whole milliseconds. Zero keeps the device On; 1 ms permits Idle; 10 ms permits Standby; anything longer permits Off. With no assertions there is no low-latency consumer and an idle device may go Off. The strictest current assertion wins, and the family-defined idle delay is measured only from the first continuously idle instant.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §16.2 requires suspension to the deepest tolerated state but does not define the assertion representation, boundary interpretation, or the behavior when no client holds an assertion. Mapping the specification's under-1-ms and under-10-ms latency classes at their millisecond boundaries is the least surprising client contract, while absence of assertions cannot otherwise be interpreted as a latency requirement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1120, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
