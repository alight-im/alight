import DocKit

/// DocKit conversion of `AH-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-043 — The hosted machine models heat from what the kernel does.", path: "tarwin/decisions/ah/ah-043-the-hosted-machine-models-heat-from-what-the-f5865a8c")
enum DecisionAH043TheHostedMachineModelsHeatFromF5865A8C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted machine models heat from what the kernel does. A CPU draws its cluster's delivered operating point's `powerMicrowatts` while it is online and executing, and nothing while offline, stopped, parked for suspend, waiting for an interrupt or in an idle state; idle states have no power of their own. `clusterEnergyMicrojoules` is a platform meter, the exact integral of that draw over counter ticks. `installThermalZones` (once, after the clusters; at most 16 zones of at most 16 trips) gives each zone an ambient temperature, the clusters it senses with a rise in millidegrees per watt each, one time constant, and optionally a shutdown temperature. A sensor reads ambient plus, per cluster, a first-order lag of the cluster's power, computed in closed form from the last power change, so a reading depends only on the machine's history and not on when it was read before. Zones raise no interrupt; they are polled. A zone found at or above its shutdown temperature cold-resets the machine with cause `.thermal`; like the watchdog (AH-015) this is noticed when a sensor is read or `thermalShutdownCount` is asked, not by a host thread. Trips are described to the kernel and not acted on by the machine.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 26.4 and 26.5 require temperature kept within limits by placement and frequency and energy estimated from the energy model, but a host has neither sensors nor a meter, so thermal policy could only be tested against scripted readings that ignore what the policy did. A sensor that follows cluster power closes the loop: capping frequency or idling CPUs is what cools the zone, and failing to is what loses the machine. Per-cluster lags that add up (superposition) keep every update under the one cluster's lock and bounded by the zones that sense it; a full thermal network between zones is not needed to test policy. Polling only matches tarwin-power's freshness window, where an event-driven zone is the driver's concern.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2051, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
