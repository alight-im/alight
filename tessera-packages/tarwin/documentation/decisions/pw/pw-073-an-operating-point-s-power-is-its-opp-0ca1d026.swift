import DocKit

/// DocKit conversion of `PW-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-073 — An operating point's power is its opp-microwatt, summed over the supplies the property…", path: "tarwin/decisions/pw/pw-073-an-operating-point-s-power-is-its-opp-0ca1d026")
enum DecisionPW073AnOperatingPointSPowerIs0CA1D026 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An operating point's power is its `opp-microwatt`, summed over the supplies the property lists; without one it is the binding's dynamic power, coefficient × V² × f, computed by tarwin-sched's `deviceTreeDynamicPowerMicrowatts` (exact, rounded up) from the CPU's `dynamic-power-coefficient` and the target of a one-supply `opp-microvolt` (one value, or target, minimum and maximum). A point with neither, with several supplies' voltages, or whose power does not fit 32 bits of microwatts has no energy point: time at its frequency is unmodelled CPU time, as for any frequency absent from the model. It stays in the point table for the frequency choice.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Firmware that states measured power knows better than a capacitance model, and the model cannot square two voltages. PW's ledger already refuses to interpolate or estimate a rate, so a point without evidence must stay out of the model rather than borrow a neighbour's power. Total CPU power is the sum over the rails that feed it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1857, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
