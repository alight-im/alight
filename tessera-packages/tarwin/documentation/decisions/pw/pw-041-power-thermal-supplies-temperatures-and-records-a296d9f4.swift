import DocKit

/// DocKit conversion of `PW-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-041 — power.thermal supplies temperatures and records frequencies itself, because the QEMU…", path: "tarwin/decisions/pw/pw-041-power-thermal-supplies-temperatures-and-records-a296d9f4")
enum DecisionPW041PowerThermalSuppliesTemperaturesAndRecordsA296D9F4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `power.thermal` supplies temperatures and records frequencies itself, because the QEMU machines have neither a sensor nor an actuator; sample freshness is measured on the machine's Boot clock, and class restriction is measured as the service a `SchedulerHeart` gives one always-runnable thread per class under `thermalThrottlePolicy(for:limits:)`, on the case's clock. The capture states `temperature-sensors 0` and `frequency-actuators 0`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §34.1 asks for "thermal policy" per reference device. On an emulated machine the policy's decisions and their enforcement points can be shown, and heat cannot; saying so in the capture keeps the case from standing in for a device run.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1825, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
