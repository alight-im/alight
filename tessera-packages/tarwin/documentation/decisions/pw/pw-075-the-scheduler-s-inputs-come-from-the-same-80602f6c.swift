import DocKit

/// DocKit conversion of `PW-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-075 — The scheduler's inputs come from the same read…", path: "tarwin/decisions/pw/pw-075-the-scheduler-s-inputs-come-from-the-same-80602f6c")
enum DecisionPW075TheSchedulerSInputsComeFrom80602F6C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The scheduler's inputs come from the same read: `DeviceTreeCPUOperatingPoints.firmwareCapacity` is `capacity-dmips-mhz` with the table's highest frequency, and `deviceTreeSchedulerPowerStates` turns a CPU's energy slice into `CPUFirmwarePowerState` values whose performance is the frequency in kilohertz. Each point also carries `clock-latency-ns`, `turbo-mode` and `opp-suspend`, and a table `opp-shared`, for the frequency hardware and the composition that forms clusters.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        tarwin-sched's `buildCPUCapacityModels` and `buildCPUFrequencyModel` take decoded firmware values and had no decoder either. Within one CPU only ratios of performance matter, and the binding's capacity is proportional to frequency, so kilohertz is exact to one part in the smallest point and fits 32 bits up to 4.29 THz. Reading the tree once for both keeps the energy ledger and the governor on one table.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1859, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
