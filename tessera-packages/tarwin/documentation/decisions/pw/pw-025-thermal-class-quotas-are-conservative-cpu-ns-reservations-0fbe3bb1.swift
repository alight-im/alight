import DocKit

/// DocKit conversion of `PW-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-025 — Thermal class quotas are conservative CPU-ns reservations in a fixed window.", path: "tarwin/decisions/pw/pw-025-thermal-class-quotas-are-conservative-cpu-ns-reservations-0fbe3bb1")
enum DecisionPW025ThermalClassQuotasAreConservativeCpu0FBE3BB1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Thermal class quotas are conservative CPU-ns reservations in a fixed window. Work charged to Background/Utility or UserInitiated while its class is uncapped in a cooler band remains charged if the band escalates within that window; usage already above the newly active cap means zero remaining allowance, computed by saturation rather than unsigned subtraction. Unused reservations are not refunded and window phase does not realign merely because a band changes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.4 orders frequency and class restrictions but does not specify reservation accounting across band transitions. Counting recent work is conservative because that work already contributed heat and was admitted under the earlier policy; saturating an exhausted allowance prevents a thermal escalation from crashing the dispatcher or manufacturing new capacity, while retaining the window phase avoids extending throttling merely because sensor state changed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1809, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
