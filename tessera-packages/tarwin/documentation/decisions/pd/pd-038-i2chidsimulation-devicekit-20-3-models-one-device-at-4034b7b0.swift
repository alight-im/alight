import DocKit

/// DocKit conversion of `PD-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-038 — I2CHIDSimulation (DeviceKit 20.3) models one device at the level of bus transactions…", path: "tarwin/decisions/pd/pd-038-i2chidsimulation-devicekit-20-3-models-one-device-at-4034b7b0")
enum DecisionPD038I2chidsimulationDevicekit203ModelsOne4034B7B0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `I2CHIDSimulation` (DeviceKit 20.3) models one device at the level of bus transactions rather than of SCL/SDA: what the device answers to a write and a read, its interrupt line, the time a reset takes (virtual, advanced by the test or by the driver's wait), sleep, and the stored feature reports. It is also the oracle: `findings` records a request before a host reset is acknowledged, while asleep, malformed, for an undeclared report, or an input read with nothing to read or shorter than the report. A reset of the device's own making may cross any request, so only a host reset obliges the host to read the notice first. In device-response fuzzing (20.4) a truthful device must have every report delivered once, in order, with no findings; a lying one must only never get an undeclared report through, never be asked anything after it is given up, and never hold the driver.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Same reasoning as PD-035: the driver under test is the shipped one, and a real device punishes protocol errors with silence, which a test cannot see without the model saying so.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2448, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
