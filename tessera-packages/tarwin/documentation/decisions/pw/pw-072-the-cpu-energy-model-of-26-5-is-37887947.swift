import DocKit

/// DocKit conversion of `PW-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-072 — The CPU energy model of §26.5 is read on a devicetree machine by…", path: "tarwin/decisions/pw/pw-072-the-cpu-energy-model-of-26-5-is-37887947")
enum DecisionPW072TheCpuEnergyModelOf2637887947 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The CPU energy model of §26.5 is read on a devicetree machine by `deviceTreeOperatingPoints` (product `TarwinPowerFirmware`): every `operating-points-v2` table of the tree, wherever its node is, and each CPU's `operating-points-v2` handle, `dynamic-power-coefficient` and `capacity-dmips-mhz`, in the kernel's CPU order, into caller-pinned tables with no allocation. The tables are kept ascending in handle, so a CPU finds its table by bisection and the read stays n log n when every CPU has its own table. A table's enabled points are kept ascending in frequency whatever order firmware lists them in; a point's rate is the first 64-bit value of `opp-hz`. The energy points and ranges it writes are a valid `CPUEnergyModelSet`; CPUs naming one table share one slice while the coefficient it was computed with is theirs, and a CPU without a table has an empty range.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.5 computes CPU energy "from the energy model and its run time per frequency" and §26.4 says firmware tables are where power data comes from, but no decoder produced the model: `CPUEnergyModelSet` could only be filled by hand. The exact-frequency lookup needs each CPU's points sorted and distinct, which is cheapest to establish once per table at the read.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1856, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
